import { graphiteSession, requestHardwareAdapter } from "./graphite.js"
import { workerFrames } from "./worker-frames.js"
import { workerSurface } from "./worker-surface.js"

// Bracket the real queue commands. The interval includes gaps in feeding
// the GPU. Pixel readback and query resolution follow the second marker.
function observer(device) {
    const canTime = device.features.has("timestamp-query")
    const querySet = canTime && device.createQuerySet({ type: "timestamp", count: 2 })
    const resolve = canTime && device.createBuffer({
        size: 16, usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC,
    })
    const buffer = device.createBuffer({
        size: 16384, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST,
    })
    return {
        begin() {
            if (!canTime) throw Error("Hardware timestamps unavailable")
            const encoder = device.createCommandEncoder()
            encoder.beginComputePass({
                timestampWrites: { querySet, beginningOfPassWriteIndex: 0 },
            }).end()
            device.queue.submit([encoder.finish()])
        },
        async finish(target, frame) {
            const encoder = device.createCommandEncoder()
            if (frame.timing) {
                encoder.beginComputePass({
                    timestampWrites: { querySet, endOfPassWriteIndex: 1 },
                }).end()
                encoder.resolveQuerySet(querySet, 0, 2, resolve, 0)
                encoder.copyBufferToBuffer(resolve, 0, buffer, 0, 16)
            }
            encoder.copyTextureToBuffer({ texture: target, origin: [0, 32] },
                { buffer, offset: 256 }, [360, 1])
            encoder.copyTextureToBuffer({ texture: target, origin: [32, 64] },
                { buffer, offset: 2048, bytesPerRow: 256 }, [1, 44])
            device.queue.submit([encoder.finish()])
            await buffer.mapAsync(GPUMapMode.READ)
            try {
                const data = buffer.getMappedRange()
                if (frame.timing) {
                    const [start, end] = new BigUint64Array(data, 0, 2)
                    if (end <= start) throw Error("Invalid GPU timestamps")
                    frame.timing.gpu = Number(end - start) / 1e6
                }
                const bytes = new Uint8Array(data)
                for (let x = 0; x < 360; ++x) {
                    const at = 256 + x * 4
                    if (bytes[at] > bytes[at + 1]) {
                        frame.x = x
                        break
                    }
                }
                if (frame.x === undefined) throw Error("Missing spring card")
                let stripe = 0
                for (let at = 2048; at < 2048 + 44 * 256; at += 256)
                    stripe = (Math.imul(stripe, 31) + bytes[at]) >>> 0
                frame.stripe = stripe
            } finally {
                buffer.unmap()
            }
        },
    }
}

export async function run(app, port) {
    const fail = error => port.postMessage({ error: error.stack ?? String(error) })
    self.addEventListener("unhandledrejection", event => fail(event.reason))
    const adapter = await requestHardwareAdapter()
    const requiredFeatures = adapter.features.has("timestamp-query") ? ["timestamp-query"] : []
    const device = await adapter.requestDevice({ requiredFeatures })
    device.onuncapturederror = event => fail(event.error)
    app.preinitializedWebGPUDevice = device
    if (!app._startDrawing()) throw Error("Graphite unavailable")
    const surface = workerSurface()
    const session = graphiteSession(app, device, 1)
    const renderer = app._openRenderer()
    const observe = observer(device)
    let gate, offset, measure, frame, frames = [], calls, allocations, callbacks, submissions
    const offer = workerFrames(app, surface, session, renderer, {
        fail,
        begin(message, sample) {
            if (message?.target) {
                offset = performance.timeOrigin - message.origin
                measure = message.measure
                gate = message.gate
            }
            if (message?.start) {
                frames = []
                callbacks = 0
                submissions = 0
            }
            if (frames.length >= 2048) throw Error("Unbounded animation")
            frame = { during: Atomics.load(gate, 0) === 1 }
            if (frame.during) ++callbacks
            if (measure) {
                observe.begin()
                frame.timing = { sample, begin: performance.now() + offset }
            }
            allocations = app._allocationRequests()
            calls = app.importCount()
        },
        recorded(message, target, moving) {
            frame.moving = moving
            if (!target) {
                if (message && !message.settle) throw Error("Missing requested frame")
                return
            }
            if (measure) frame.timing.submit = performance.now() + offset
            frame.calls = app.importCount() - calls
            frame.allocations = app._allocationRequests() - allocations
            return observe.finish(target, frame)
        },
        submitted() {
            if (frame.during && Atomics.load(gate, 0) === 1) ++submissions
        },
        completed(message, result) {
            if (result.depth !== 1) throw Error("Submission depth exceeded")
            if (measure) frame.timing.done = result.done + offset
            frame.during &&= Atomics.load(gate, 0) === 1
            if (frame.during) Atomics.add(gate, 1, 1)
            frames.push(frame)
        },
        acknowledge({ ticket, finish }, accepted) {
            port.postMessage({ ticket, accepted, frame, callbacks, submissions, frames: finish ? frames : undefined })
        },
        wake(ticket) { port.postMessage({ wake: ticket }) },
    })
    port.onmessage = ({ data }) => {
        if (!data.close) return offer(data)
        surface.detach()
        app._closeRenderer(renderer)
        if (!app._pollDrawing(1) || session.stats().inFlight) throw Error("Outstanding work")
        session.close()
        if (app.proxyCount() !== 1) throw Error("Worker proxy " + app.firstProxy)
        const { vendor, architecture } = adapter.info
        port.postMessage({ vendor, architecture, stats: session.stats() })
    }
    port.postMessage({ ready: true })
}
