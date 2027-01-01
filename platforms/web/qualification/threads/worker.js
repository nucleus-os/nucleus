import { drawInto, graphiteSession, requestHardwareAdapter } from "./graphite.js"
import { workerSurface } from "./worker-surface.js"

// The control and Graphite both blend half-opaque blue over the right half
// of a red WebGPU texture. Copy to the canvas only after both writes.
function paint(device, target, app) {
    const size = [target.width, target.height]
    const texture = device.createTexture({
        size, format: "rgba8unorm",
        usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_SRC,
    })
    const encoder = device.createCommandEncoder()
    const pass = encoder.beginRenderPass({ colorAttachments: [{
        view: texture.createView(), loadOp: "clear", storeOp: "store", clearValue: [1, 0, 0, 1],
    }] })
    if (!app) {
        const module = device.createShaderModule({ code: `
            @vertex fn vertex(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
                let p = array(vec2f(-1,-1), vec2f(3,-1), vec2f(-1,3));
                return vec4f(p[i], 0, 1);
            }
            @fragment fn fragment() -> @location(0) vec4f { return vec4f(0,0,1,128.0/255.0); }
        ` })
        pass.setPipeline(device.createRenderPipeline({
            layout: "auto", vertex: { module },
            fragment: { module, targets: [{ format: texture.format, blend: {
                color: { srcFactor: "src-alpha", dstFactor: "one-minus-src-alpha" },
                alpha: { srcFactor: "one", dstFactor: "one-minus-src-alpha" },
            } }] },
        }))
        pass.setScissorRect(target.width / 2, 0, target.width / 2, target.height)
        pass.draw(3)
    }
    pass.end()
    device.queue.submit([encoder.finish()])
    if (app && !drawInto(app, () => texture, () => app._blend()))
        throw Error("Graphite rejected worker recording")
    const copy = device.createCommandEncoder()
    copy.copyTextureToTexture({ texture }, { texture: target }, size)
    device.queue.submit([copy.finish()])
    texture.destroy()
}

// Read back just two interior samples after submission, on the worker.
async function verify(device, target) {
    const buffer = device.createBuffer({ size: 8, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST })
    const encoder = device.createCommandEncoder()
    for (const offset of [0, 4]) {
        const origin = [target.width * (offset ? 3 : 1) / 4, target.height / 2]
        encoder.copyTextureToBuffer({ texture: target, origin }, { buffer, offset }, [1, 1])
    }
    device.queue.submit([encoder.finish()])
    try {
        await buffer.mapAsync(GPUMapMode.READ)
        const actual = new Uint8Array(buffer.getMappedRange())
        const expected = [255, 0, 0, 255, 127, 0, 128, 255]
        if (expected.some((value, index) => Math.abs(value - actual[index]) > 1))
            throw Error("Incorrect reference pixels: " + actual)
    } finally {
        buffer.destroy()
    }
}

export async function run(app, port) {
    if (!crossOriginIsolated || !(app.HEAPU8.buffer instanceof SharedArrayBuffer))
        throw Error("Worker lacks isolated shared Wasm memory")
    const bootstrap = app.proxyCount()
    if (bootstrap !== 1) throw Error("Missing asynchronous proxy control: " + bootstrap)
    const record = { adapters: [], frames: [] }
    let phase = "worker WebGPU"
    const fail = error => port.postMessage({ error: phase + ": " + error, stack: error.stack })
    self.addEventListener("unhandledrejection", event => fail(event.reason))
    async function acquire() {
        const adapter = await requestHardwareAdapter()
        const { vendor, architecture } = adapter.info
        record.adapters.push({ vendor, architecture })
        const device = await adapter.requestDevice()
        device.addEventListener("uncapturederror", event => fail(event.error))
        return device
    }
    function receive(request) {
        return new Promise(resolve => {
            port.onmessage = ({ data }) => resolve(data)
            if (request) port.postMessage({ request })
        })
    }
    const surface = workerSurface()
    let session
    try {
        let size = await receive()
        surface.attach(size.target)
        surface.update(size.width, size.height, true)
        const initial = await acquire()
        async function check() {
            const device = session?.device ?? initial
            const complete = await surface.frame(device, (acquireTexture, time) => {
                const target = acquireTexture()
                if (!Number.isFinite(time) || target.width !== size.width || target.height !== size.height)
                    throw Error("Incorrect worker frame geometry or timestamp")
                paint(device, target, session && app)
                const pixels = verify(device, target)
                const fence = session ? session.fence() : device.queue.onSubmittedWorkDone().then(() => true)
                return Promise.all([pixels, fence]).then(([, done]) => done)
            })
            if (!complete) throw Error("Missing completion")
            record.frames.push({ phase, width: size.width, height: size.height })
        }
        await check()
        phase = "Graphite"
        app.preinitializedWebGPUDevice = initial
        if (!app._startDrawing()) throw Error("Could not initialize Emdawn and Graphite")
        session = graphiteSession(app, initial, 1)
        await check()

        phase = "visibility and resize"
        const hidden = await receive("hide")
        const unexpected = () => { throw Error("Drew a cancelled or hidden frame") }
        const scheduled = surface.frame(initial, unexpected)
        surface.update(size.width, size.height, hidden.visible)
        if (await scheduled !== false || await surface.frame(initial, unexpected) !== false)
            throw Error("Published while hidden")
        size = await receive("resume")
        surface.update(size.width, size.height, size.visible)
        await check()

        phase = "canvas replacement"
        const next = await receive("replace")
        const stale = await surface.frame(initial, acquireTexture => {
            paint(initial, acquireTexture(), app)
            const fence = session.fence()
            surface.attach(next.target)
            return fence
        })
        if (stale !== false) throw Error("Retired canvas published")
        size = next
        surface.update(size.width, size.height, true)
        await check()

        phase = "device replacement"
        const [published, replaced, loss] = await surface.frame(initial, acquireTexture => {
            paint(initial, acquireTexture(), app)
            const fence = session.fence()
            initial.destroy()
            const recovery = session.replace(initial, acquire)
            return Promise.all([fence, recovery, initial.lost])
        })
        if (published || !replaced || loss.reason !== "destroyed" || session.generation !== 2)
            throw Error("Incorrect device retirement")
        await check()
        if (!app._pollDrawing(1)) throw Error("Graphite still busy at teardown")
        record.session = session.stats()
        if (record.session.inFlight || record.session.publishedFrame !== record.session.submittedFrames)
            throw Error("Unretired or missing submission after device recovery")
        surface.detach()
        session.close()
        record.graphicsProxies = app.proxyCount() - bootstrap
        if (record.graphicsProxies)
            throw Error("Worker graphics proxied " + record.graphicsProxies + " times: " + app.firstProxy)
        port.postMessage({ request: "done", record })
        port.close()
    } catch (error) {
        fail(error)
    }
}
