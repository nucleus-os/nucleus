import { drawInto, graphiteSession, requestHardwareAdapter } from "./graphite.js"
import { workerSurface } from "./worker-surface.js"

// Read the same interior samples as the native fill and retained painting
// controls. Pixel data never travels back through the document.
async function inspect(device, target, selected) {
    const read = device.createBuffer({ size: 8, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ })
    const encoder = device.createCommandEncoder()
    for (const offset of [0, 4]) {
        const origin = [offset ? target.width - 32 : 32, 32]
        encoder.copyTextureToBuffer({ texture: target, origin }, { buffer: read, offset }, [1, 1])
    }
    device.queue.submit([encoder.finish()])
    try {
        await read.mapAsync(GPUMapMode.READ)
        const actual = new Uint8Array(read.getMappedRange())
        const expected = selected ? [0, 255, 0, 255, 255, 0, 0, 255] : [255, 0, 0, 255, 0, 255, 0, 255]
        if (expected.some((value, i) => Math.abs(actual[i] - value) > 1))
            throw Error("Unexpected paint and GPUView samples " + actual)
    } finally {
        read.destroy()
    }
}

export async function run(app, port) {
    if (!crossOriginIsolated || !(app.HEAPU8.buffer instanceof SharedArrayBuffer))
        throw Error("Unshared drawing pthread")
    const fail = error => port.postMessage({ error: error.stack ?? String(error) })
    self.addEventListener("unhandledrejection", event => fail(event.reason))
    const adapter = await requestHardwareAdapter()
    async function open(owner) {
        const device = await owner.requestDevice()
        device.onuncapturederror = event => fail(event.error)
        return device
    }
    const initial = await open(adapter)
    app.preinitializedWebGPUDevice = initial
    if (!app._startDrawing()) throw Error("Graphite unavailable")
    const session = graphiteSession(app, initial, 1)
    const surface = workerSurface()
    let renderer = app._openRenderer()
    async function process(message) {
        const device = session.device
        if (message.loseDevice) {
            app._closeRenderer(renderer)
            device.destroy()
            if (!await session.replace(device, async () => open(await requestHardwareAdapter())))
                throw Error("Device not replaced")
            renderer = app._openRenderer()
            return { generation: session.generation }
        }
        if (message.close) {
            surface.detach()
            app._closeRenderer(renderer)
            if (!app._pollDrawing(1)) throw Error("Pending work on close")
            session.close()
            if (app.proxyCount() !== 1) throw Error("Unexpected worker proxy " + app.firstProxy)
            return { stats: session.stats(), vendor: adapter.info.vendor, proxies: app.proxyCount() - 1 }
        }
        if (message.target) surface.attach(message.target)
        surface.update(message.width, message.height, true)
        const result = await surface.frame(device, acquire => {
            let target
            function texture() {
                if (message.gate) {
                    // Pause inside Swift composition with the revision leased.
                    port.postMessage({ paused: true })
                    if (Atomics.wait(message.gate, 0, 0, 15000) === "timed-out")
                        throw Error("No document events while recording")
                }
                return target = acquire()
            }
            if (message.stale && app._drawRevision(renderer, message.stale) !== -1)
                throw Error("Retired worker request took a pending revision")
            const status = drawInto(app, texture, () => app._drawRevision(renderer, message.ticket))
            if (message.unchanged) {
                if (status !== 1 || target) throw Error("Repainted an unchanged scene")
                return true
            }
            if (status !== 0 || !target) throw Error("Revision failed " + status)
            const pixels = message.selected === undefined ? null : inspect(device, target, message.selected)
            const complete = Promise.all([pixels, session.fence()]).then(([, fence]) => {
                if (!fence) throw Error("Missing submission")
                return true
            })
            if (message.replacement) surface.attach(message.replacement)
            return complete
        })
        return { ticket: message.ticket, accepted: result }
    }
    port.onmessage = ({ data }) => process(data).then(result => port.postMessage(result), fail)
    port.postMessage({ ready: true })
}
