import create from "./app.mjs"
import assets from "./assets.json"
import { SwiftRuntime } from "./runtime.mjs"
import { applicationLifetime, frameRequests, launchApplication } from "./application.js"
import { bindDocument } from "./document.js"
import { canvasSize } from "./canvas.js"
import { runRenderer } from "./renderer.js"

// One integrity-checked module contains both entry points. Bindings can
// access the document at module scope, so load them only on the document.
if (typeof document === "undefined") self.runRenderer = runRenderer
else openWindow()

function openWindow() {
    const status = document.querySelector("aside")
    const region = document.querySelector("main")
    const retry = document.querySelector("#retry")
    const lifetime = applicationLifetime()
    let canvas = document.querySelector("canvas")

    function replace() {
        const next = canvas.cloneNode(false)
        canvas.replaceWith(next)
        canvas = next
        return canvas
    }

    function start() {
        retry.hidden = true
        status.textContent = "Preparing application…"
        const attempt = new AbortController()
        const signal = AbortSignal.any([attempt.signal, lifetime.signal])
        function fail(error) {
            if (signal.aborted) return
            attempt.abort()
            region.hidden = true
            status.hidden = false
            status.textContent = "Could not run this application. " + (error.message ?? error)
            retry.hidden = false
            console.error(error?.stack ?? String(error))
        }
        launch(canvas, replace, status, region, signal, fail).catch(fail)
    }
    retry.addEventListener("click", () => {
        replace()
        start()
    }, { signal: lifetime.signal })
    start()
}

async function launch(canvas, replace, status, region, signal, fail) {
    if (!isSecureContext) throw Error("Use HTTPS or localhost.")
    if (!crossOriginIsolated || typeof SharedArrayBuffer === "undefined")
        throw Error("Cross-origin isolation is required. Check COOP and COEP response headers.")
    if (!globalThis.Worker || !canvas.transferControlToOffscreen)
        throw Error("Workers and OffscreenCanvas transfer are required.")

    // Hidden documents can suspend both animation loops before the first
    // submission. Give startup a full visible interval on return.
    let deadline
    function watchStartup() {
        clearTimeout(deadline)
        if (!document.hidden)
            deadline = setTimeout(() => fail(Error("Render worker startup timed out.")), 30000)
    }
    document.addEventListener("visibilitychange", watchStartup, { signal })
    watchStartup()
    let worker, url, app, port, host, listeners, observer
    let generation, limit, connected = false, ticket, dirty = true, launched = false
    signal.addEventListener("abort", () => {
        clearTimeout(deadline)
        observer?.disconnect()
        listeners?.abort()
        worker?.terminate()
        port?.close()
        if (url) URL.revokeObjectURL(url)
        host?.detach()
        if (host) app._closeUI()
    }, { once: true })

    // Worker has no integrity option. Verify the exact script bytes against
    // the HTML trust root before creating a private module URL.
    const script = document.querySelector('script[type="module"][integrity]')
    const fetchAsset = (path, integrity) =>
        fetch(path, { signal, integrity, mode: "same-origin", redirect: "error" })
    const [module, code] = await Promise.all([
        WebAssembly.compileStreaming(fetchAsset(new URL("./app.wasm", import.meta.url), assets.wasm))
            .catch(error => { throw Error("Check the Wasm file, integrity and MIME type. " + error) }),
        fetchAsset(import.meta.url, script.integrity).then(response => response.blob())
            .catch(error => { throw Error("Check the worker script and its integrity. " + error) }),
    ])
    signal.throwIfAborted()
    url = URL.createObjectURL(code)
    const runtime = new SwiftRuntime({ sharedMemory: true })
    const failed = Promise.withResolvers()
    const options = {
        onAbort: reason => fail(Error("Wasm aborted. " + reason)),
        createWorker(options) {
            signal.throwIfAborted()
            if (worker) throw Error("Only one render worker is supported.")
            worker = new Worker(url, options)
            worker.addEventListener("error", event => fail(Error("Render worker failed. " + event.message)))
            return worker
        },
        instantiateWasm(imports, receive) {
            imports.javascript_kit = runtime.wasmImports
            imports.bjs = new Proxy({}, {
                get: (_, name) => () => { throw Error("Unexpected BridgeJS call " + name) },
            })
            WebAssembly.instantiate(module, imports).then(instance => {
                signal.throwIfAborted()
                runtime.setInstance(instance)
                receive(instance, module)
            }).catch(failed.reject)
            return {}
        },
    }
    app = await Promise.race([create(options), failed.promise])
    signal.throwIfAborted()
    if (!(app.HEAPU8.buffer instanceof SharedArrayBuffer))
        throw Error("The application requires shared Wasm memory.")
    const channel = Promise.withResolvers()
    app.connected = channel.resolve
    if (!app._startWorker()) throw Error("Could not start the render pthread.")
    port = await channel.promise
    if (signal.aborted) return port.close()

    const frames = frameRequests(signal, () => connected && launched && !ticket, time => {
        if (!canvas.clientWidth || !canvas.clientHeight) return
        if (!app._prepareUIFrame()) return frames.request()
        const { width, height, scale, pixelWidth, pixelHeight } = canvasSize(canvas, limit)
        const result = app._uiFrame(width, height, scale, pixelWidth, pixelHeight, dirty, time)
        if (result !== 0) throw Error("Could not publish the window. " + result)
        dirty = false
        ticket = app._submittedUIFrame()
        port.postMessage({ generation, ticket, width: pixelWidth, height: pixelHeight,
            origin: performance.timeOrigin })
    }, fail)
    function invalidate() {
        dirty = true
        frames.request()
    }
    observer = new ResizeObserver(invalidate)
    document.addEventListener("visibilitychange", invalidate, { signal })

    async function receive(data) {
        if (signal.aborted) return
        if (data.error) {
            if (data.stack) console.error(data.stack)
            throw Error(data.error)
        }
        if (data.lost) {
            connected = false
            frames.suspend()
            observer.disconnect()
            listeners?.abort()
            if (ticket) app._completeUIFrame(ticket, false)
            ticket = undefined
            app._releaseWebImages()
            canvas = replace()
        } else if (data.generation) {
            generation = data.generation
            limit = data.limit
            const size = canvasSize(canvas, limit)
            const target = canvas.transferControlToOffscreen()
            port.postMessage({ generation, target, width: size.pixelWidth, height: size.pixelHeight }, [target])
        } else if (data.connected) {
            connected = true
            if (!host) {
                host = bindDocument(app, region, document.getElementById("type-size"), frames.request)
                host.binding.resource = name => Object.hasOwn(assets.resources, name) ? assets.resources[name] : null
                const { bind } = await import("./bindings.js")
                signal.throwIfAborted()
                bind(signal, assets.resources)
                await launchApplication(app, runtime, host.binding, frames.request, signal)
                launched = true
            }
            observer.observe(canvas)
            invalidate()
        } else if (data.wake) {
            if (data.wake === app._submittedUIFrame()) frames.request()
        } else if (data.ticket === ticket && ticket) {
            if (!app._completeUIFrame(ticket, data.accepted)) throw Error("Unexpected frame completion.")
            ticket = undefined
            if (!data.accepted) return invalidate()
            if (!listeners || listeners.signal.aborted) {
                listeners = new AbortController()
                host.attach(canvas, listeners.signal)
                document.removeEventListener("visibilitychange", watchStartup)
                clearTimeout(deadline)
                status.hidden = true
                region.hidden = false
            }
            frames.resume()
        }
    }
    port.onmessage = ({ data }) => receive(data).catch(fail)
    port.onmessageerror = () => fail(Error("Could not receive a render worker message."))
}
