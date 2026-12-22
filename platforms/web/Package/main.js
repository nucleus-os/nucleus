import create from "./app.mjs"
import assets from "./assets.json"
import { SwiftRuntime } from "./runtime.mjs"
import { applicationLifetime, frameRequests, launchApplication } from "./application.js"
import { bindDocument } from "./document.js"
import { canvasSurface } from "./canvas.js"
import { startGraphite, drawInto, graphiteSession } from "./graphite.js"
import { bind } from "./bindings.js"

const status = document.querySelector("aside")
const { signal, close } = applicationLifetime()

function fail(error) {
    if (signal.aborted) return
    status.hidden = false
    status.textContent = "Could not run this application. " + error
    console.error(error?.stack ?? String(error))
    close()
}

async function start() {
    if (!isSecureContext) throw Error("Use HTTPS or localhost.")
    if (!navigator.gpu) throw Error("Hardware WebGPU is required.")
    const url = new URL("./app.wasm", import.meta.url)
    const module = await WebAssembly.compileStreaming(
        fetch(url, { signal, integrity: assets.wasm, mode: "same-origin", redirect: "error" }),
    ).catch(error => { throw Error("Check the Wasm file, integrity and MIME type. " + error) })
    signal.throwIfAborted()
    let recover
    async function acquire() {
        // Chromium can return null while its GPU process initializes.
        // Retry on the next browser frame without selecting a software adapter.
        const options = { powerPreference: "high-performance" }
        let adapter = await navigator.gpu.requestAdapter(options)
        if (!adapter) {
            await new Promise(requestAnimationFrame)
            signal.throwIfAborted()
            adapter = await navigator.gpu.requestAdapter(options)
        }
        if (!adapter || adapter.info.isFallbackAdapter) throw Error("Hardware WebGPU is unavailable.")
        const device = await adapter.requestDevice()
        device.lost.then(info => {
            if (signal.aborted) return
            if (!recover) return fail("Device lost during startup. " + info.message)
            recover(device).catch(fail)
        })
        device.onuncapturederror = event => fail(event.error.message)
        return device
    }

    const device = await acquire()
    if (signal.aborted) return device.destroy()
    let renderer, surface, host, app
    signal.addEventListener("abort", () => {
        try {
            surface?.detach()
            host?.detach()
            app?._closeUI()
        } finally {
            if (renderer) renderer.close()
            else device.destroy()
        }
    }, { once: true })
    const runtime = new SwiftRuntime()
    const failed = Promise.withResolvers()
    const options = {
        instantiateWasm(imports, receive) {
            imports.javascript_kit = runtime.wasmImports
            imports.bjs = Object.create(null)
            for (const item of WebAssembly.Module.imports(module)) {
                if (item.module === "bjs")
                    imports.bjs[item.name] = () => { throw Error("Unexpected BridgeJS call " + item.name) }
            }
            WebAssembly.instantiate(module, imports).then(instance => {
                runtime.setInstance(instance)
                receive(instance, module)
            }).catch(failed.reject)
            return {}
        },
    }
    // Arbitrary clients may draw backdrops spanning the full canvas.
    const drawing = {}
    app = await Promise.race([startGraphite(create, device, fail, options, drawing), failed.promise])
    signal.throwIfAborted()
    const region = document.querySelector("main")
    renderer = graphiteSession(app, device, drawing, 2)
    const frames = frameRequests(signal, () => surface.active && renderer.available, async time => {
        // Leave the previous image visible while reclaiming old revisions.
        if (!app._prepareUIFrame()) {
            frames.request()
            return
        }
        const result = surface.submit(renderer.device, (target, width, height) =>
            drawInto(app, target, () => app._uiFrame(width, height, time, target.width / width)))
        if (result !== undefined && await renderer.fence() && !status.hidden) {
            // Publish the landmark only with the first visible frame.
            status.hidden = true
            region.hidden = false
        }
    }, fail)
    surface = canvasSurface(document.querySelector("canvas"), frames.request,
        (canvas, lifetime) => host.attach(canvas, lifetime), 320)
    host = bindDocument(app, region, document.getElementById("type-size"), frames.request)
    recover = async old => {
        if (renderer.device !== old) return
        frames.suspend()
        surface.detach()
        if (await renderer.replace(old, acquire) && !signal.aborted) surface.replace()
    }
    host.binding.resource = name => Object.hasOwn(assets.resources, name) ? assets.resources[name] : null
    bind(signal, assets.resources)
    await launchApplication(app, runtime, host.binding, frames.request, signal)
    signal.throwIfAborted()
    surface.connect()
}

start().catch(fail)
