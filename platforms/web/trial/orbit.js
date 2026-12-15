import { hardwareDevice, startGraphite, beginDrawing, configure, complete } from "./gpu.js"
import { SwiftRuntime } from "./runtime.mjs"
import { applicationLifetime, frameRequests, launchApplication } from "./application.js"

let canvas = document.querySelector("canvas")
const sample = canvas.dataset.sample ?? "orbit"
const moving = sample === "pelagia"
const drawing = moving ? { analytic: false, tileWidth: 2048 } : {}
const frameLimit = moving ? 2 : 1
const status = document.querySelector("aside")
const { signal, close } = applicationLifetime()
let stopped = false
signal.addEventListener("abort", () => { stopped = true })
function fail(reason) {
    if (stopped) return
    close()
    console.error(reason?.stack ?? String(reason))
    status.hidden = false
    status.querySelector("p").textContent = String(reason)
}
async function start() {
    const startTime = performance.now()
    const probe = location.hash.slice(1)
    let recover
    function lost(old, info) {
        if (stopped) return
        if (!recover) return fail("Device lost during startup: " + info.message)
        recover(old).catch(fail)
    }
    let device = await hardwareDevice(probe, fail, lost)
    if (stopped) return device.destroy()
    let releaseScene
    signal.addEventListener("abort", () => {
        try { releaseScene?.() } finally { device?.destroy() }
    }, { once: true })
    const runtime = new SwiftRuntime()
    const module = await WebAssembly.compileStreaming(fetch("./" + sample + ".wasm", { signal }))
    signal.throwIfAborted()
    const importsByModule = {}
    for (const item of WebAssembly.Module.imports(module)) {
        importsByModule[item.module] = (importsByModule[item.module] ?? 0) + 1
    }
    if (probe) console.log("Orbit imports", JSON.stringify(importsByModule))
    const failed = Promise.withResolvers()
    const loading = startGraphite("./" + sample + ".mjs", device, fail, {
        instantiateWasm(imports, receive) {
            imports.javascript_kit = runtime.wasmImports
            imports.bjs = Object.create(null)
            for (const item of WebAssembly.Module.imports(module)) {
                if (item.module === "bjs")
                    imports.bjs[item.name] = () => {
                        throw Error("Unexpected BridgeJS call " + item.name)
                    }
            }
            WebAssembly.instantiate(module, imports)
                .then((instance) => {
                    runtime.setInstance(instance)
                    receive(instance, module)
                })
                .catch(failed.reject)
            return {}
        },
    }, drawing)
    const app = await Promise.race([loading, failed.promise])
    const region = document.querySelector("#semantics")
    const bindings = region && await import("./document.js")
    const notebook = sample === "notes" && await import("./notebook.js")
    signal.throwIfAborted()
    if (notebook) notebook.bindNotebook(signal)
    let context
    let inFlight = 0
    const frames = frameRequests(signal, () => context && device && inFlight < frameLimit, render, fail)
    const schedule = frames.request
    const documentHost = bindings && bindings.bindDocument(app, region, document.getElementById("type-size"), schedule)
    if (probe === "notes") window.nucleusDocument = documentHost.binding
    let generation = 1,
        testingLoss = false
    let listeners = new AbortController()
    const resize = new ResizeObserver(invalidate)
    releaseScene = () => {
        listeners.abort()
        resize.disconnect()
        documentHost?.detach()
        if (probe === "notes") delete window.nucleusDocument
        app._releaseWebImages?.()
        app._closeUI()
        document.removeEventListener("visibilitychange", invalidate)
        context?.unconfigure()
    }
    let width, height
    const input = []
    let submittedFrames = 0,
        publishedFrame = 0,
        animating = false,
        retryingSurface = false,
        dirty = true
    async function render(time) {
        if (stopped || document.hidden || !device) return
        const submitted = device
        if (dirty) {
            if (!canvas.clientWidth || !canvas.clientHeight) return
            dirty = false
            width = Math.max(320, canvas.clientWidth)
            height = canvas.clientHeight
            const scale = Math.min(
                2,
                devicePixelRatio,
                device.limits.maxTextureDimension2D / Math.max(width, height),
            )
            canvas.width = Math.round(width * scale)
            canvas.height = Math.round(height * scale)
            configure(context, device)
        }
        const [action, x, y, received] = input[0] ?? [0, 0, 0]
        const measuredWidth = probe === "pace-pelagia" ? width : 0
        const begin = measuredWidth ? performance.now() : 0
        const target = context.getCurrentTexture()
        app.target = target
        let selection
        try {
            selection = app._uiFrame(width, height, time, action, x * width, y * height)
        } finally {
            app.target = null
        }
        // Only -4 precedes paintUI and leaves both the scene and input untouched.
        // Reconfigure on a new animation tick so Chrome can expire this texture.
        if (selection === -4) {
            const detail = `Graphite rejected canvas texture (-4): ${target.width}x${target.height} ` +
                `${target.format} usage=${target.usage} canvas=${canvas.width}x${canvas.height} ` +
                `generation=${generation} frame=${submittedFrames} inFlight=${inFlight} ` +
                `visibility=${document.visibilityState}`
            if (retryingSurface) throw Error(detail + " after reconfiguration")
            console.warn(detail + ". Retrying on the next frame.")
            retryingSurface = true
            invalidate()
            return
        }
        if (selection < 0) throw Error("Frame failed " + selection)
        retryingSurface = false
        if (input.length) input.shift()
        const sent = begin && performance.now()
        if (testingLoss) {
            testingLoss = false
            // Invalidate this submission before its completion can publish.
            submitted.destroy()
            return
        }
        const stale = () => stopped || submitted !== device
        // Each submission owns its queue fence. Allow one later animation frame
        // without making the older fence wait for the entire context to idle.
        const frame = ++submittedFrames
        inFlight++
        animating = moving && (selection & 1)
        if (animating) schedule()
        try {
            const done = await complete(submitted, app, stale, () => frame < submittedFrames)
            if (begin && !stale())
                console.log(
                    "frame", measuredWidth, begin, sent - begin, done - sent, inFlight,
                    received ? sent - received : 0, app._contextBytes(0), app._recorderBytes(0),
                )
        } catch (error) {
            if (!stale()) throw error
        }
        if (stale()) return
        inFlight--
        if (frame <= publishedFrame) return
        publishedFrame = frame
        if (probe && !canvas.dataset.generation)
            console.log(
                "Orbit completion",
                generation,
                performance.now() - startTime,
                app.HEAPU8.byteLength,
            )
        // Probe metadata must not invalidate DOM attributes on every live frame.
        if (probe) {
            canvas.dataset.generation = generation
            canvas.dataset.selection = selection
            document.body.dataset.completed = sample
        }
        if (!status.hidden) status.hidden = true
        if (dirty || input.length || animating) schedule()
    }
    function attach() {
        const listen = (type, fn) => canvas.addEventListener(type, fn, { signal: listeners.signal })
        if (documentHost) {
            documentHost.attach(canvas, listeners.signal)
            resize.observe(canvas)
            return
        }
        for (const [type, action] of Object.entries({
            pointerdown: 1,
            pointerup: 2,
            pointermove: 3,
            pointercancel: 4,
        })) {
            listen(type, (event) => {
                if (!event.isPrimary || (action === 1 && event.button !== 0)) return
                if (action === 1) {
                    canvas.focus({ preventScroll: true })
                    canvas.setPointerCapture(event.pointerId)
                }
                const rect = canvas.getBoundingClientRect()
                if (action === 3 && input.at(-1)?.[0] === 3) input.pop()
                input.push([
                    action,
                    (event.clientX - rect.left) / rect.width,
                    (event.clientY - rect.top) / rect.height,
                    event.timeStamp,
                ])
                schedule()
            })
        }
        // Signed key actions correspond to TrialScene.dispatch. Positive means key down.
        const keys = [
            "Space",
            "Enter",
            "ArrowLeft",
            "ArrowRight",
            "ArrowUp",
            "ArrowDown",
            "Home",
            "End",
        ]
        for (const type of ["keydown", "keyup"]) {
            listen(type, (event) => {
                const index = keys.indexOf(event.code)
                if (index < 0 || event.ctrlKey || event.altKey || event.metaKey) return
                event.preventDefault()
                input.push([(10 + index) * (type === "keydown" ? 1 : -1), 0, 0])
                schedule()
            })
        }
        resize.observe(canvas)
    }
    function invalidate() {
        dirty = true
        schedule()
    }
    recover = async (old) => {
        if (device !== old) return
        device = null
        frames.suspend()
        listeners.abort()
        resize.disconnect()
        context.unconfigure()
        // Drain Graphite callbacks on later turns, never wait in the render turn.
        app._releaseWebImages?.()
        const deadline = performance.now() + 5000
        while (!app._pollDrawing(1)) {
            if (stopped) return
            if (performance.now() > deadline) throw Error("Lost context did not retire")
            await new Promise((resolve) => setTimeout(resolve, 4))
        }
        const next = await hardwareDevice(probe, fail, lost)
        if (stopped) return next.destroy()
        device = next
        generation++
        retryingSurface = false
        app.preinitializedWebGPUDevice = next
        inFlight = 0
        animating = false
        beginDrawing(app, drawing)
        const replacement = canvas.cloneNode(false)
        delete replacement.dataset.selection
        delete replacement.dataset.generation
        const focused = document.activeElement === canvas
        canvas.replaceWith(replacement)
        canvas = replacement
        if (focused) canvas.focus({ preventScroll: true })
        context = canvas.getContext("webgpu")
        listeners = new AbortController()
        attach()
        invalidate()
    }
    if (probe === "orbit" || probe === "pelagia" || probe === "notes")
        window.loseAfterSubmit = () => {
            testingLoss = true
            schedule()
        }
    if (probe === "pelagia")
        window.frameSample = () => ({
            generation, submittedFrames, publishedFrame, inFlight, stopped,
            visible: !document.hidden,
            heap: app.HEAPU8.byteLength,
            allocated: app._allocatedBytes(),
            context: app._contextBytes(0),
            recorder: app._recorderBytes(0),
        })
    await launchApplication(app, runtime, documentHost?.binding, schedule, signal)
    if (probe) console.log("Orbit application resumed", performance.now() - startTime)
    if (stopped) return
    context = canvas.getContext("webgpu")
    attach()
    document.addEventListener("visibilitychange", invalidate)
    schedule()
}
start().catch(fail)
