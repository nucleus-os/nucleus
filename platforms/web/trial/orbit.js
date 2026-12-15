import { hardwareDevice, startGraphite, configure, complete } from "./gpu.js"
import { SwiftRuntime } from "./runtime.mjs"

let canvas = document.querySelector("canvas")
const sample = canvas.dataset.sample ?? "orbit"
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
    })
    const app = await Promise.race([loading, failed.promise])
    const launched = Promise.withResolvers()
    globalThis.orbitDriver = {
        nextTurn: () => new Promise((resolve) => setTimeout(resolve, 0)),
        ready: launched.resolve,
    }
    runtime.main()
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
        document.removeEventListener("visibilitychange", invalidate)
        context.unconfigure()
        device?.destroy()
    })
    let width, height
    const input = []
    let pending = false,
        dirty = true
    function schedule() {
        if (pending || stopped || document.hidden || !device) return
        pending = true
        ticket = requestAnimationFrame((time) => render(time).catch(fail))
    }
    async function render(time) {
        if (stopped) return
        if (document.hidden) {
            pending = false
            return
        }
        const submitted = device
        if (dirty) {
            if (!canvas.clientWidth || !canvas.clientHeight) {
                pending = false
                return
            }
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
        const [action, x, y] = input.shift() ?? [0, 0, 0]
        app.target = context.getCurrentTexture()
        let selection
        try {
            selection = app._uiFrame(width, height, time, action, x * width, y * height)
        } finally {
            app.target = null
        }
        if (selection < 0) throw Error("Frame failed " + selection)
        if (testingLoss) {
            testingLoss = false
            // Invalidate this submission before its completion can publish.
            submitted.destroy()
            return
        }
        const stale = () => stopped || submitted !== device
        try {
            await complete(submitted, app, stale)
        } catch (error) {
            if (!stale()) throw error
        }
        if (stale()) return
        if (probe && !canvas.dataset.generation)
            console.log(
                "Orbit completion",
                generation,
                performance.now() - startTime,
                app.HEAPU8.byteLength,
            )
        canvas.dataset.generation = generation
        canvas.dataset.selection = selection
        document.body.dataset.completed = sample
        status.hidden = true
        pending = false
        if (dirty || input.length || (sample === "pelagia" && (selection & 1))) schedule()
    }
    function attach() {
        const listen = (type, fn) => canvas.addEventListener(type, fn, { signal: listeners.signal })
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
        cancelAnimationFrame(ticket)
        listeners.abort()
        resize.disconnect()
        context.unconfigure()
        // Drain Graphite callbacks on later turns, never wait in the render turn.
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
        app.preinitializedWebGPUDevice = next
        if (!app._startDrawing(0, 1, 0, 0, 0)) throw Error("Graphite reconstruction failed")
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
    if (probe === "orbit")
        window.loseAfterSubmit = () => {
            testingLoss = true
            schedule()
        }
    attach()
    document.addEventListener("visibilitychange", invalidate)
    schedule()
}
start().catch(fail)
