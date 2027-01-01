import { launchApplication, applicationLifetime } from "./application.js"
import { bindDocument } from "./document.js"

let phase = "load"
const log = []
function report(error, record) {
    return fetch(globalThis.reportURL, {
        method: "POST",
        headers: { "Content-Type": error ? "text/plain" : "application/octet-stream" },
        body: error ? [phase, ...log, error.stack ?? error].join("\n") : JSON.stringify(record, null, 2) + "\n",
    })
}
addEventListener("error", event => report(event.message))
addEventListener("unhandledrejection", event => report(event.reason))

async function check() {
    if (!crossOriginIsolated) throw Error("No isolation")
    const { default: create } = await import("./app.js")
    const { SwiftRuntime } = await import("./runtime.js")
    const runtime = new SwiftRuntime({ sharedMemory: true })
    const module = await WebAssembly.compileStreaming(fetch("./app.wasm"))
    const imports = {}
    for (const entry of WebAssembly.Module.imports(module))
        imports[entry.module] = (imports[entry.module] ?? 0) + 1
    const app = await create({
        onAbort: reason => report("Wasm aborted " + reason),
        print: line => log.push(line), printErr: line => log.push(line),
        instantiateWasm(imports, receive) {
            imports.javascript_kit = runtime.wasmImports
            imports.bjs = new Proxy({}, {
                get: (_, name) => () => { throw Error("Unexpected BridgeJS call " + name) },
            })
            WebAssembly.instantiate(module, imports).then(instance => {
                runtime.setInstance(instance)
                receive(instance, module)
            }).catch(report)
            return {}
        },
    })
    if (!(app.HEAPU8.buffer instanceof SharedArrayBuffer)) throw Error("Unshared application")
    phase = "start pthread"
    const channel = new Promise(resolve => { app.connected = resolve })
    if (!app._startWorker()) throw Error("Could not start renderer")
    const port = await channel
    let response
    function wait() {
        response = Promise.withResolvers()
        return response.promise
    }
    let stalled
    const ready = wait()
    port.onmessage = ({ data }) => {
        if (data.error) return report(data.stack ?? data.error)
        if (data.wake) {
            if (data.wake === app._submittedUIFrame()) wake(data.wake)
            return
        }
        if (data.paused) return stalled()
        response.resolve(data)
    }
    if (!(await ready).ready) throw Error("Renderer failed to initialize")
    phase = "launch window"
    const { signal } = applicationLifetime()
    const region = document.querySelector("main")
    let invalidations = 0
    const invalidate = () => { ++invalidations }
    const host = bindDocument(app, region, document.getElementById("type-size"), invalidate)
    host.binding.resource = () => null
    let wake = invalidate
    if (globalThis.progress) {
        phase = "independent progress"
        app._motionInput(0, 0)
        await launchApplication(app, runtime, host.binding, invalidate, signal)
        const canvas = document.querySelector("canvas")
        host.attach(canvas, signal)
        const { compare } = await import("./progress.js")
        const result = await compare(app, port, wait, canvas, region, Boolean(globalThis.measure),
            callback => { wake = callback })
        host.detach()
        app._closeUI()
        port.close()
        await report(null, { browser: navigator.userAgent, ...result })
        return
    }
    // Never read or write the machine's clipboard. Keep the browser adapter
    // and the JS promise boundary, including a request outstanding at detach.
    const reading = Promise.withResolvers(), late = Promise.withResolvers()
    let reads = 0
    Object.defineProperty(navigator, "clipboard", { value: {
        readText() {
            if (++reads === 1) return Promise.resolve("π")
            reading.resolve()
            return late.promise
        },
    } })
    const events = [], hits = [], frames = []
    let geometry = 0
    const dispatch = app._webEvent
    app._webEvent = () => {
        events.push(host.binding.current.kind)
        if (host.binding.current.kind === "pointermove")
            hits.push({ geometry, frame: frames.length, x: host.binding.current.x })
        return dispatch()
    }
    await launchApplication(app, runtime, host.binding, invalidate, signal)
    let canvas = document.querySelector("canvas")
    let listeners = new AbortController()
    host.attach(canvas, listeners.signal)
    const target = canvas.transferControlToOffscreen()
    async function frame(name, options = {}) {
        phase = name
        const time = await new Promise(requestAnimationFrame)
        if (!app._prepareUIFrame()) throw Error("Missing frame credit")
        const scale = options.scale ?? 1
        const width = canvas.clientWidth * scale, height = canvas.clientHeight * scale
        const status = app._uiFrame(canvas.clientWidth, canvas.clientHeight, scale,
            width, height, !options.unchanged && !options.incremental, time)
        if (status !== 0) throw Error("Publication failed " + status)
        if (!frames.length || frames.at(-1).width !== width || frames.at(-1).height !== height)
            geometry = frames.length + 1
        const ticket = app._submittedUIFrame()
        if (options.stale && (app._completeUIFrame(options.stale, true) || app._prepareUIFrame()))
            throw Error("Late completion released the current frame")
        const result = wait()
        port.postMessage({ ticket, width, height, origin: performance.timeOrigin, ...options },
            [options.target, options.replacement].filter(Boolean))
        const { ticket: completed, accepted } = await result
        if (accepted !== !options.replacement) throw Error("Wrong canvas generation")
        if (!app._completeUIFrame(completed, accepted)) throw Error("Wrong frame credit")
        frames.push({ name, width, height, accepted })
        return ticket
    }

    await frame("attach", { target })
    await frame("prepare")
    await frame("first paint", { selected: false })
    await frame("idle", { unchanged: true })
    const [button, paste, replace] = region.querySelectorAll("button")
    const input = region.querySelector("input")
    if (button?.textContent !== "Select" || input?.ariaLabel !== "Title")
        throw Error("Missing accessible controls " + region.innerHTML)
    const gate = new Int32Array(new SharedArrayBuffer(4))
    stalled = () => {
        try {
            const before = invalidations
            button.click()
            input.focus()
            // A headless document can change activeElement without OS focus.
            if (!document.hasFocus()) input.dispatchEvent(new FocusEvent("focus"))
            input.value = "AΩ"
            input.dispatchEvent(new InputEvent("input", { data: "AΩ", inputType: "insertText" }))
            if (document.activeElement !== input || invalidations === before || app._prepareUIFrame())
                throw Error("Document failed to dispatch while the worker was stalled")
        } finally {
            Atomics.store(gate, 0, 1)
            Atomics.notify(gate, 0)
        }
    }
    await frame("stalled recorder", { gate, selected: false })
    await frame("edit", { selected: true, incremental: true })
    if (button.textContent !== "Clear" || input.ariaLabel !== "Title AΩ" || input.value !== "AΩ")
        throw Error("Incorrect edit projection " + input.value + " " + region.innerHTML)
    input.setSelectionRange(1, 2)
    input.dispatchEvent(new Event("selectionchange"))
    input.dispatchEvent(new CompositionEvent("compositionstart"))
    input.dispatchEvent(new CompositionEvent("compositionupdate", { data: "あ" }))
    await frame("composition", { selected: true })
    input.value = "Aあ"
    input.dispatchEvent(new CompositionEvent("compositionend", { data: "あ" }))
    await frame("commit", { selected: true })
    if (input.ariaLabel !== "Title Aあ" || input.selectionStart !== 2 || input.selectionEnd !== 2)
        throw Error("Composition or selection lost " + input.ariaLabel)
    paste.click()
    await frame("paste", { selected: true })
    if (input.ariaLabel !== "Title Aあπ") throw Error("Clipboard edit failed " + input.ariaLabel)
    await frame("scale", { scale: 1.5, selected: true })
    canvas.style.width = "416px"
    await frame("resize", { selected: true })
    const rect = canvas.getBoundingClientRect()
    canvas.dispatchEvent(new PointerEvent("pointermove", {
        pointerId: 1, pointerType: "mouse", clientX: rect.left + 232, clientY: rect.top + 32,
    }))
    if (hits.length !== 1 || hits[0].geometry !== hits[0].frame || hits[0].x !== 232 ||
        canvas.style.cursor !== "pointer")
        throw Error("Stale pointer geometry")
    if (button.style.left !== "144px" || document.activeElement !== input)
        throw Error("Resize displaced the controls")
    // Headless Chromium has no tab switcher. Drive the production listeners.
    Object.defineProperty(document, "hidden", { configurable: true, value: true })
    document.dispatchEvent(new Event("visibilitychange"))
    delete document.hidden
    document.dispatchEvent(new Event("visibilitychange"))
    if (events.slice(-2).join() !== "background,active") throw Error("Missing scene transition")
    await frame("resume", { selected: true })
    paste.click()
    await reading.promise
    listeners.abort()
    const fresh = document.createElement("canvas")
    fresh.width = 416
    fresh.height = 160
    const replacement = fresh.transferControlToOffscreen()
    Atomics.store(gate, 0, 0)
    stalled = () => {
        replace.click()
        Atomics.store(gate, 0, 1)
        Atomics.notify(gate, 0)
    }
    const stale = await frame("detach", { gate, replacement, selected: true })
    canvas.replaceWith(fresh)
    canvas = fresh
    listeners = new AbortController()
    host.attach(canvas, listeners.signal)
    await frame("new root", { stale })
    late.resolve("stale")
    await frame("prepare replacement")
    await frame("restore", { selected: false })
    const current = region.querySelector("input")
    if (input.isConnected || button.isConnected || current?.ariaLabel !== "Title" ||
        current.value !== "" || region.querySelector("button")?.textContent !== "Select")
        throw Error("Retired editor affected its replacement " + region.innerHTML)
    phase = "device loss"
    const replaced = wait()
    port.postMessage({ loseDevice: true })
    if ((await replaced).generation !== 2) throw Error("Device generation unchanged")
    app._releaseWebImages()
    await frame("reconnect")
    await frame("prepare device")
    await frame("recovered", { selected: false })
    window.dispatchEvent(new PageTransitionEvent("pagehide", { persisted: true }))
    if (signal.aborted) throw Error("Cached page lost its scene")
    phase = "close"
    const result = wait()
    port.postMessage({ close: true })
    const record = await result
    listeners.abort()
    host.detach()
    app._releaseWebImages()
    app._closeUI()
    window.dispatchEvent(new PageTransitionEvent("pagehide"))
    if (!signal.aborted) throw Error("Navigation did not close the application")
    port.close()
    if (region.childElementCount) throw Error("Retained detached semantics")
    await report(null, { browser: navigator.userAgent, ...record, imports, events, hits, frames })
}
check().catch(report)
