import { configure } from "./canvas.js"

// The document transfers fresh canvases and sends physical sizes and
// visibility. All context access, including retirement, stays on the worker.
export function workerSurface() {
    let canvas, context, device, pending
    let visible = false, generation = 0

    function invalidate() {
        ++generation
        if (pending) {
            cancelAnimationFrame(pending.id)
            pending.resolve(false)
            pending = null
        }
    }

    function detach() {
        invalidate()
        context?.unconfigure()
        canvas = context = device = null
        visible = false
    }

    function prepare(owner) {
        if (device === owner) return
        invalidate()
        configure(context, owner)
        device = owner
    }

    return {
        detach, prepare,
        attach(next) {
            detach()
            canvas = next
            context = canvas.getContext("webgpu")
            if (!context) throw Error("Worker WebGPU canvas unavailable")
        },
        update(width, height, show) {
            if (visible === show && width === canvas.width && height === canvas.height) return
            invalidate()
            visible = show
            if (width !== canvas.width) canvas.width = width
            if (height !== canvas.height) canvas.height = height
        },
        // Acquire only for new pixels. Submit synchronously in this callback. Only
        // completion may yield. A retired generation cannot publish a result.
        frame(owner, submit) {
            if (!visible || !context || !canvas.width || !canvas.height) return Promise.resolve(false)
            if (pending) throw Error("Worker frame already scheduled")
            prepare(owner)
            const current = generation
            return new Promise((resolve, reject) => {
                const id = requestAnimationFrame(time => {
                    pending = null
                    try {
                        const completion = submit(() => context.getCurrentTexture(), time)
                        Promise.resolve(completion).then(
                            result => resolve(current === generation && result),
                            error => current === generation ? reject(error) : resolve(false))
                    } catch (error) {
                        reject(error)
                    }
                })
                pending = { id, resolve }
            })
        },
    }
}
