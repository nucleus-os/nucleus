// Only check pages inject observers into the verified worker. The SDK
// exposes no readback channel to application documents.
function observeDrawing(name) {
    const channel = new BroadcastChannel(name)
    let last, device, copyFrame

    // The worker terminates with this test.
    function intercept(type, name, make) {
        const original = type.prototype[name]
        type.prototype[name] = make(original)
    }

    // A worker canvas expires at callback return, before the next microtask.
    const request = self.requestAnimationFrame.bind(self)
    self.requestAnimationFrame = callback => request(time => {
        callback(time)
        copyFrame?.()
        copyFrame = null
    })
    intercept(GPUCanvasContext, "getCurrentTexture", current => function () {
        const texture = current.call(this)
        if (!(this.canvas instanceof OffscreenCanvas)) return texture
        device = this.getConfiguration().device
        channel.postMessage({ frame: true })
        const owner = device
        copyFrame = () => {
            const { width, height, format } = texture
            if (!last || last.owner !== owner || last.copy.width !== width || last.copy.height !== height) {
                last = {
                    owner,
                    copy: owner.createTexture({
                        size: [width, height], format,
                        usage: GPUTextureUsage.COPY_DST | GPUTextureUsage.COPY_SRC,
                    }),
                }
            }
            const encoder = owner.createCommandEncoder()
            encoder.copyTextureToTexture({ texture }, { texture: last.copy }, [width, height])
            owner.queue.submit([encoder.finish()])
        }
        return texture
    })

    const shaders = new WeakMap(), drawn = new Set()
    intercept(GPUDevice, "createRenderPipeline", create => function (descriptor) {
        const pipeline = create.call(this, descriptor)
        shaders.set(pipeline, descriptor.fragment?.entryPoint)
        return pipeline
    })
    intercept(GPUDevice, "createRenderPipelineAsync", create => async function (descriptor) {
        const pipeline = await create.call(this, descriptor)
        shaders.set(pipeline, descriptor.fragment?.entryPoint)
        return pipeline
    })
    intercept(GPURenderPassEncoder, "setPipeline", set => function (pipeline) {
        const shader = shaders.get(pipeline)
        if (shader && !drawn.has(shader)) {
            drawn.add(shader)
            channel.postMessage({ shader })
        }
        return set.call(this, pipeline)
    })

    // The pixels of a part of the last frame, without padding.
    async function read(x, y, width, height) {
        const { owner, copy } = last
        const bytesPerRow = Math.ceil(width / 64) * 256
        const buffer = owner.createBuffer({
            size: bytesPerRow * height, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
        })
        const encoder = owner.createCommandEncoder()
        encoder.copyTextureToBuffer(
            { texture: copy, origin: [x, y] }, { buffer, bytesPerRow }, [width, height])
        owner.queue.submit([encoder.finish()])
        await buffer.mapAsync(GPUMapMode.READ)
        const mapped = new Uint8Array(buffer.getMappedRange())
        const data = new Uint8Array(width * height * 4)
        for (let row = 0; row < height; row++)
            data.set(mapped.subarray(row * bytesPerRow, row * bytesPerRow + width * 4), row * width * 4)
        buffer.destroy()
        return { width, height, data }
    }

    channel.onmessage = async ({ data: { id, rect, lose } }) => {
        if (lose) return device.destroy()
        try {
            const scale = rect && last.copy.width / rect.width
            const image = rect
                ? await read(Math.floor(rect.x * scale), Math.floor(rect.y * scale), 1, 1)
                : await read(0, 0, last.copy.width, last.copy.height)
            channel.postMessage({ id, image })
        } catch (error) { channel.postMessage({ id, error: String(error) }) }
    }
}

// Carries the checks' result, or the page's own failure, to the lane.
(() => {
    const report = document.currentScript.dataset.report
    const name = crypto.randomUUID()
    globalThis.browserChannel = new BroadcastChannel(name)
    const create = URL.createObjectURL
    URL.createObjectURL = function (blob) {
        if (blob.type.includes("javascript")) {
            const prefix = "(" + observeDrawing + ")(" + JSON.stringify(name) + ");\n"
            blob = new Blob([prefix, blob], { type: blob.type })
        }
        return create.call(URL, blob)
    }
    let sent = false
    const lines = []
    for (const level of ["log", "warn", "error"]) {
        const write = console[level]
        console[level] = (...values) => {
            lines.push(values.map(value => value?.stack ?? String(value)).join(" "))
            if (lines.length > 40) lines.shift()
            write.apply(console, values)
        }
    }
    globalThis.bitmeadowReport = failures => {
        if (sent) return
        sent = true
        const type = failures ? "text/plain" : "application/octet-stream"
        const body = failures && [failures, "The page's last output:", ...lines].join("\n")
        fetch(report, { method: "POST", headers: { "Content-Type": type }, body })
    }
    window.addEventListener("error", event => bitmeadowReport(event.error?.stack || event.message || "Script failed to load"))
    window.addEventListener("unhandledrejection", event => bitmeadowReport(event.reason?.stack ?? String(event.reason)))
    const status = document.querySelector("aside")
    new MutationObserver(() => {
        if (!status.hidden && status.textContent.startsWith("Could not")) bitmeadowReport(status.textContent)
    }).observe(status, { attributes: true, childList: true, subtree: true })
})()
