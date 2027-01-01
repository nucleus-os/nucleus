package bitmeadowrun

// Keep the probe in the CLI's Go source closure so changes participate
// in the same recipe keys as the rest of the preview server.
const checkScript = `// Loaded only by the loopback check. A headless compositor screenshot can
// be transparent even when WebGPU has submitted a complete canvas.
(() => {
    const report = document.currentScript.dataset.report
    const capture = document.currentScript.hasAttribute("data-capture")
    const status = document.querySelector("aside")
    const main = document.querySelector("main")
    let sent = false, captured = !capture, visible = false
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

    function finish() {
        if (!visible || !captured) return
        if (capture) send("image/png", captured)
        else send("application/octet-stream", "")
    }
    if (capture) {
        const name = crypto.randomUUID()
        const channel = new BroadcastChannel(name)
        channel.onmessage = ({ data }) => {
            if (data.error) return fail(data.error)
            captured = data
            channel.close()
            finish()
        }
        // Install the probe in the disposable worker only. The SDK has no
        // screenshot API or document access to WebGPU objects.
        const create = URL.createObjectURL
        URL.createObjectURL = function (blob) {
            if (blob.type.includes("javascript")) {
                const prefix = "(" + observe + ")(" + JSON.stringify(name) + "," + snapshot + ");\n"
                blob = new Blob([prefix, blob], { type: blob.type })
            }
            return create.call(URL, blob)
        }
    }

    function observe(name, snapshot) {
        const channel = new BroadcastChannel(name)
        const proto = GPUCanvasContext.prototype
        const current = proto.getCurrentTexture
        const request = self.requestAnimationFrame.bind(self)
        let copy
        proto.getCurrentTexture = function () {
            const texture = current.call(this)
            const { device } = this.getConfiguration()
            copy = () => snapshot(device, texture)
            return texture
        }
        // Submit the copy before returning from the worker callback.
        self.requestAnimationFrame = callback => request(time => {
            callback(time)
            if (!copy) return
            proto.getCurrentTexture = current
            self.requestAnimationFrame = request
            copy().then(blob => channel.postMessage(blob),
                error => channel.postMessage({ error: String(error) }))
            copy = null
        })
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
    const observer = new MutationObserver(() => {
        if (!status.hidden) {
            if (!status.textContent.startsWith("Preparing")) fail(status.textContent)
            return
        }
        if (main.hidden) return
        observer.disconnect()
        visible = true
        finish()
    })
    observer.observe(status, { attributes: true, childList: true, subtree: true })
    observer.observe(main, { attributes: true, attributeFilter: ["hidden"] })
})()
`
