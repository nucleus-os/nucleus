package nucleusrun

// softwareScript lets a page draw through an adapter that renders in
// software.
const softwareScript = `if (globalThis.GPUAdapterInfo) {
    Object.defineProperty(GPUAdapterInfo.prototype, "isFallbackAdapter", { get: () => false })
}
`

// Keep the probe in the CLI's Go source closure so changes participate
// in the same recipe keys as the rest of the preview server.
const checkScript = `// Loaded only by the loopback check. A headless compositor screenshot can
// be transparent even when WebGPU has submitted a complete canvas.
(() => {
    const report = document.currentScript.dataset.report
    const capture = document.currentScript.hasAttribute("data-capture")
    const status = document.querySelector("aside")
    const main = document.querySelector("main")
    let sent = false, image
    function send(type, body) {
        if (sent) return
        sent = true
        fetch(report, { method: "POST", headers: { "Content-Type": type }, body })
    }
    function fail(message) {
        send("text/plain", String(message))
    }
    window.addEventListener("error", event => fail(event.message || "Script failed to load"))
    window.addEventListener("unhandledrejection", event => fail(event.reason))

    if (capture && globalThis.GPUCanvasContext) {
        const proto = GPUCanvasContext.prototype
        const current = proto.getCurrentTexture
        proto.getCurrentTexture = function () {
            const texture = current.call(this)
            if (this.canvas !== document.querySelector("canvas")) return texture
            const { device } = this.getConfiguration()
            // The SDK submits synchronously after acquiring its RGBA8 target.
            // Queue the readback before the browser expires that target.
            queueMicrotask(() => {
                if (sent || image) return
                image = snapshot(device, texture)
                image.catch(fail)
            })
            return texture
        }
    }

    async function snapshot(device, texture) {
        const { width, height } = texture
        const bytesPerRow = Math.ceil(width / 64) * 256
        const buffer = device.createBuffer({
            size: bytesPerRow * height,
            usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
        })
        try {
            const encoder = device.createCommandEncoder()
            encoder.copyTextureToBuffer({ texture }, { buffer, bytesPerRow }, [width, height])
            device.queue.submit([encoder.finish()])
            await buffer.mapAsync(GPUMapMode.READ)
            const mapped = new Uint8Array(buffer.getMappedRange())
            const pixels = new ImageData(width, height)
            for (let y = 0; y < height; y++) {
                const start = y * bytesPerRow
                pixels.data.set(mapped.subarray(start, start + width * 4), y * width * 4)
            }
            // The surface uses opaque alpha mode.
            for (let i = 3; i < pixels.data.length; i += 4) pixels.data[i] = 255
            const canvas = new OffscreenCanvas(width, height)
            canvas.getContext("2d").putImageData(pixels, 0, 0)
            return await canvas.convertToBlob({ type: "image/png" })
        } finally {
            buffer.destroy()
        }
    }

    // The SDK reveals the semantic root only after the first GPU fence.
    const observer = new MutationObserver(async () => {
        if (!status.hidden) return fail(status.textContent)
        if (main.hidden) return
        observer.disconnect()
        if (!capture) return send("application/octet-stream", "")
        if (!image) return fail("No WebGPU canvas was submitted")
        try { send("image/png", await image) } catch (error) { fail(error) }
    })
    observer.observe(status, { attributes: true, childList: true, subtree: true })
    observer.observe(main, { attributes: true, attributeFilter: ["hidden"] })
})()
`
