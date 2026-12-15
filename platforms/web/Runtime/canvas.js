export function configure(context, device) {
    context.configure({
        device,
        format: "rgba8unorm",
        alphaMode: "opaque",
        usage:
            GPUTextureUsage.RENDER_ATTACHMENT |
            GPUTextureUsage.TEXTURE_BINDING |
            GPUTextureUsage.COPY_SRC |
            GPUTextureUsage.COPY_DST,
    })
}

// The presentation surface owns one canvas generation. Replacing a device
// retires only its listeners and context, leaving the Swift scene alive.
export function canvasSurface(canvas, request, attach, minimumWidth) {
    let context, listeners, width, height
    let dirty = true, retrying = false
    const invalidate = () => {
        dirty = true
        request()
    }
    const resize = new ResizeObserver(invalidate)
    function detach() {
        listeners?.abort()
        resize.disconnect()
        context?.unconfigure()
        context = null
    }
    function connect() {
        if (context) throw Error("Canvas already connected")
        context = canvas.getContext("webgpu")
        if (!context) throw Error("WebGPU canvas unavailable")
        listeners = new AbortController()
        attach(canvas, listeners.signal)
        resize.observe(canvas)
        document.addEventListener("visibilitychange", invalidate, { signal: listeners.signal })
        invalidate()
    }
    return {
        get canvas() { return canvas },
        get active() { return !!context },
        connect, detach,
        replace() {
            if (context) throw Error("Detach before canvas replacement")
            const replacement = canvas.cloneNode(false)
            const focused = document.activeElement === canvas
            canvas.replaceWith(replacement)
            canvas = replacement
            if (focused) canvas.focus({ preventScroll: true })
            retrying = false
            connect()
        },
        submit(device, draw) {
            if (dirty) {
                if (!canvas.clientWidth || !canvas.clientHeight) return
                width = Math.max(minimumWidth, canvas.clientWidth)
                height = canvas.clientHeight
                const scale = Math.min(2, devicePixelRatio,
                    device.limits.maxTextureDimension2D / Math.max(width, height))
                canvas.width = Math.max(1, Math.round(width * scale))
                canvas.height = Math.max(1, Math.round(height * scale))
                configure(context, device)
                dirty = false
            }
            const target = context.getCurrentTexture()
            const result = draw(target, width, height)
            // -4 occurs before Swift consumes input. Let Chrome expire this
            // texture before reconfiguring once on the next animation turn.
            if (result === -4) {
                const detail = `Graphite rejected canvas texture (-4): ${target.width}x${target.height} ` +
                    `${target.format} usage=${target.usage} canvas=${canvas.width}x${canvas.height} ` +
                    `visibility=${document.visibilityState}`
                if (retrying) throw Error(detail + " after reconfiguration")
                console.warn(detail + ". Retrying on the next frame.")
                retrying = true
                invalidate()
                return
            }
            if (result < 0) throw Error("Frame failed " + result)
            retrying = false
            return result
        },
    }
}
