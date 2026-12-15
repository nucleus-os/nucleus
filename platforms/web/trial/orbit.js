import { hardwareDevice, startGraphite, beginDrawing, configure, complete } from "./gpu.js"
import { SwiftRuntime } from "./runtime.mjs"

let canvas = document.querySelector("canvas")
const sample = canvas.dataset.sample ?? "orbit"
const moving = sample === "pelagia"
const drawing = moving ? { analytic: false, tileWidth: 2048 } : {}
const frameLimit = moving ? 2 : 1
const status = document.querySelector("aside")
let stopped = false
function fail(reason) {
    stopped = true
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
    if (stopped) return
    const runtime = new SwiftRuntime()
    const module = await WebAssembly.compileStreaming(fetch("./" + sample + ".wasm"))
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
    const documentHost = region && (await import("./document.js")).bindDocument(app, region, schedule)
    const launched = Promise.withResolvers()
    let needsFrame = false
    let requestFrame
    globalThis.orbitDriver = {
        nextTurn: () => new Promise((resolve) => setTimeout(resolve, 0)),
        ready: launched.resolve,
        invalidate: () => {
            needsFrame = true
            requestFrame?.()
        },
    }
    app._installWebHost()
    runtime.main()
    if (!app._webHostStarted()) throw Error("Application did not present a window")
    await launched.promise
    delete globalThis.orbitDriver
    if (probe) console.log("Orbit application resumed", performance.now() - startTime)
    if (stopped) return
    let context = canvas.getContext("webgpu")
    let generation = 1,
        ticket,
        testingLoss = false
    let listeners = new AbortController()
    const resize = new ResizeObserver(invalidate)
    window.addEventListener("pagehide", (event) => {
        if (event.persisted) return
        stopped = true
        cancelAnimationFrame(ticket)
        listeners.abort()
        resize.disconnect()
        documentHost?.detach()
        document.removeEventListener("visibilitychange", invalidate)
        context.unconfigure()
        device?.destroy()
    })
    let width, height
    const input = []
    let submittedFrames = 0,
        publishedFrame = 0,
        inFlight = 0,
        animating = false,
        pending = false,
        retryingSurface = false,
        dirty = true
    function schedule() {
        if (pending || stopped || document.hidden || !device || inFlight >= frameLimit) return
        pending = true
        ticket = requestAnimationFrame((time) => render(time).catch(fail))
    }
    async function render(time) {
        pending = false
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
        needsFrame = false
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
        if (dirty || input.length || animating || needsFrame) schedule()
    }
    function attach() {
        const listen = (type, fn) => canvas.addEventListener(type, fn, { signal: listeners.signal })
        if (documentHost) listen("wheel", (event) => {
            if (event.ctrlKey) return
            event.preventDefault()
            documentHost.wheel(event, event.offsetX, event.offsetY)
        })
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
        if (!documentHost) for (const type of ["keydown", "keyup"]) {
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
        cancelAnimationFrame(ticket)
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
        pending = false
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
    requestFrame = schedule
    attach()
    document.addEventListener("visibilitychange", invalidate)
    schedule()
}
start().catch(fail)
