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

// Only the document measures layout. After transfer only the worker may
// set the canvas backing dimensions or acquire a texture.
export function canvasSize(canvas, limit) {
    const width = Math.max(320, canvas.clientWidth)
    const height = Math.max(1, canvas.clientHeight)
    const scale = Math.min(2, devicePixelRatio, limit / Math.max(width, height))
    return { width, height, scale,
        pixelWidth: Math.max(1, Math.round(width * scale)),
        pixelHeight: Math.max(1, Math.round(height * scale)) }
}
