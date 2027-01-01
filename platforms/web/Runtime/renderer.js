import { graphiteSession, requestHardwareAdapter } from "./graphite.js"
import { workerSurface } from "./worker-surface.js"
import { workerFrames } from "./worker-frames.js"

// The Emscripten pthread owns the device, its JS handles and all GPU work.
// Device replacement preserves the application but retires the old canvas,
// including any callbacks still holding its submission credit.
export async function runRenderer(app, port) {
    if (!crossOriginIsolated || !(app.HEAPU8.buffer instanceof SharedArrayBuffer))
        throw Error("The render worker requires cross-origin isolation and shared Wasm memory.")
    if (!self.requestAnimationFrame) throw Error("Worker animation callbacks are required.")
    const surface = workerSurface()
    let session, renderer, owner, offer, connected = false
    const fail = error => port.postMessage({ error: error.message ?? String(error), stack: error.stack })
    self.addEventListener("unhandledrejection", event => fail(event.reason))

    async function acquire() {
        const adapter = await requestHardwareAdapter()
        const device = await adapter.requestDevice()
        device.onuncapturederror = event => fail(event.error)
        device.lost.then(() => recover(device)).catch(fail)
        return device
    }

    function ready() {
        renderer = app._openRenderer()
        owner = new AbortController()
        const { signal } = owner
        offer = workerFrames(app, surface, session, renderer, {
            signal,
            fail(error) { if (!signal.aborted) fail(error) },
            acknowledge({ ticket }, accepted) { port.postMessage({ ticket, accepted }) },
            wake(ticket) { port.postMessage({ wake: ticket }) },
        })
        port.postMessage({ generation: session.generation, limit: session.device.limits.maxTextureDimension2D })
    }

    async function recover(device) {
        if (!session || session.device !== device) return
        if (!connected) throw Error("WebGPU device lost during startup.")
        connected = false
        owner.abort()
        surface.detach()
        app._closeRenderer(renderer)
        port.postMessage({ lost: true })
        if (await session.replace(device, acquire)) ready()
    }

    const device = await acquire()
    app.preinitializedWebGPUDevice = device
    if (!app._startDrawing()) throw Error("Could not start Graphite on the render worker.")
    session = graphiteSession(app, device, 1)
    port.onmessage = ({ data }) => {
        if (data.generation !== session.generation || owner.signal.aborted) return
        try {
            if (data.target) {
                surface.attach(data.target)
                surface.update(data.width, data.height, true)
                surface.prepare(session.device)
                connected = true
                port.postMessage({ connected: true })
            } else if (connected) {
                offer(data)
            }
        } catch (error) { fail(error) }
    }
    ready()
}
