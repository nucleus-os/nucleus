// Device and queue operations have no knowledge of the document or canvas.
export async function requestHardwareAdapter(signal) {
    if (!navigator.gpu) throw Error("Hardware WebGPU is required.")
    const options = { powerPreference: "high-performance" }
    let adapter = await navigator.gpu.requestAdapter(options)
    // Chromium can return null while its GPU process initializes.
    if (!adapter) {
        await new Promise(requestAnimationFrame)
        signal?.throwIfAborted()
        adapter = await navigator.gpu.requestAdapter(options)
    }
    if (!adapter || adapter.info.isFallbackAdapter) throw Error("Hardware WebGPU is unavailable.")
    return adapter
}

function beginDrawing(app) {
    if (!app._startDrawing())
        throw Error("Graphite initialization failed")
}

export async function startGraphite(module, device, fail, options = {}) {
    const create = typeof module === "function" ? module : (await import(module)).default
    const app = await create({ ...options, preinitializedWebGPUDevice: device, onAbort: fail })
    beginDrawing(app)
    return app
}

// The application calls `acquire` for the texture it draws a frame into, during
// `draw` alone. The submitted commands hold references of their own.
export function drawInto(app, acquire, draw) {
    if (app.target) throw Error("Nested frame")
    app.target = acquire
    try {
        return draw()
    } finally {
        app.target = null
    }
}

export async function complete(device, app, stopped, hasLaterWork = () => false) {
    await device.queue.onSubmittedWorkDone()
    const done = performance.now()
    while (!stopped() && !app._pollDrawing(0) && !hasLaterWork())
        await new Promise((r) => setTimeout(r, 0))
    return done
}

// A fence belongs to one submission on one device. Never poll a replacement
// context from a previous generation or let an older completion publish.
export function graphiteSession(app, initial, limit) {
    if (!Number.isSafeInteger(limit) || limit < 1) throw RangeError("Invalid submission limit")
    let device = initial
    let generation = 1, submittedFrames = 0, publishedFrame = 0, inFlight = 0
    let closed = false
    return {
        get device() { return device },
        get available() { return !!device && inFlight < limit },
        get generation() { return generation },
        stats: () => ({ generation, submittedFrames, publishedFrame, inFlight }),
        async fence() {
            if (!device || inFlight >= limit) throw Error("No Graphite submission capacity")
            const owner = device
            const frame = ++submittedFrames
            ++inFlight
            const stale = () => owner !== device
            let done
            try {
                done = await complete(owner, app, stale, () => frame < submittedFrames)
            } catch (error) {
                if (!stale()) throw error
            } finally {
                if (!stale()) --inFlight
            }
            if (stale() || frame <= publishedFrame) return
            publishedFrame = frame
            return { done, depth: inFlight + 1 }
        },
        async replace(old, acquire) {
            if (device !== old || closed) return false
            device = null
            inFlight = 0
            app._releaseWebImages?.()
            const deadline = performance.now() + 5000
            while (!closed && !app._pollDrawing(1)) {
                if (performance.now() > deadline) throw Error("Lost context did not retire")
                await new Promise(resolve => setTimeout(resolve, 4))
            }
            if (closed) return false
            const next = await acquire()
            if (closed) {
                next.destroy()
                return false
            }
            device = next
            app.preinitializedWebGPUDevice = next
            beginDrawing(app)
            ++generation
            return true
        },
        close() {
            if (closed) return
            closed = true
            const old = device
            device = null
            if (!old) return
            try { app._releaseWebImages?.() } finally { old.destroy() }
        },
    }
}
