import { hardwareDevice } from "./gpu.js"
import { startGraphite, drawInto, graphiteSession } from "./graphite.js"
import { canvasSurface } from "./canvas.js"
import { SwiftRuntime } from "./runtime.mjs"
import { applicationLifetime, frameRequests, launchApplication } from "./application.js"

const canvas = document.querySelector("canvas")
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
    const device = await hardwareDevice(probe, fail, lost)
    if (stopped) return device.destroy()
    let releaseScene, renderer
    signal.addEventListener("abort", () => {
        try { releaseScene?.() } finally {
            if (renderer) renderer.close()
            else device.destroy()
        }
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
    renderer = graphiteSession(app, device, drawing, frameLimit)
    const frames = frameRequests(signal, () => surface.active && renderer.available, render, fail)
    const schedule = frames.request
    const surface = canvasSurface(canvas, schedule, attach, 320)
    const documentHost = bindings && bindings.bindDocument(app, region, document.getElementById("type-size"), schedule)
    if (probe === "notes") window.nucleusDocument = documentHost.binding
    let testingLoss = false
    releaseScene = () => {
        surface.detach()
        documentHost?.detach()
        if (probe === "notes") delete window.nucleusDocument
        if (!app._closeUI()) console.error("Scene teardown failed")
    }
    const input = []
    async function render(time) {
        const [action, x, y, received] = input[0] ?? [0, 0, 0]
        let begin, measuredWidth
        const selection = surface.submit(renderer.device, (target, width, height) => {
            if (probe === "pace-pelagia") {
                measuredWidth = width
                begin = performance.now()
            }
            return drawInto(app, target, () => app._uiFrame(width, height, time, action, x * width, y * height))
        })
        if (selection === undefined) return
        if (input.length) input.shift()
        const sent = begin && performance.now()
        if (testingLoss) {
            testingLoss = false
            renderer.device.destroy()
            return
        }
        const fence = renderer.fence()
        const animating = moving && (selection & 1)
        if (animating) schedule()
        const completion = await fence
        if (!completion) return
        if (begin) console.log(
            "frame", measuredWidth, begin, sent - begin, completion.done - sent, completion.depth,
            received ? sent - received : 0, app._contextBytes(0), app._recorderBytes(0),
        )
        const canvas = surface.canvas
        const generation = renderer.generation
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
        if (input.length || animating) schedule()
    }
    function attach(canvas, signal) {
        delete canvas.dataset.selection
        delete canvas.dataset.generation
        const listen = (type, fn) => canvas.addEventListener(type, fn, { signal })
        if (documentHost) {
            documentHost.attach(canvas, signal)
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
    }
    recover = async old => {
        if (renderer.device !== old) return
        frames.suspend()
        surface.detach()
        if (await renderer.replace(old, () => hardwareDevice(probe, fail, lost)) && !stopped)
            surface.replace()
    }
    if (probe === "orbit" || probe === "pelagia" || probe === "notes")
        window.loseAfterSubmit = () => {
            testingLoss = true
            schedule()
        }
    if (probe === "pelagia")
        window.frameSample = () => ({
            ...renderer.stats(), stopped,
            visible: !document.hidden,
            heap: app.HEAPU8.byteLength,
            allocated: app._allocatedBytes(),
            context: app._contextBytes(0),
            recorder: app._recorderBytes(0),
        })
    await launchApplication(app, runtime, documentHost?.binding, schedule, signal)
    if (probe) console.log("Orbit application resumed", performance.now() - startTime)
    if (stopped) return
    surface.connect()
}
start().catch(fail)
