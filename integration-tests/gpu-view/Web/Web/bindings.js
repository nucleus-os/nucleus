// What the checks need from the page: the canvas's pixels, when frames stop,
// how long the page was ever blocked, and a way to lose the GPU device.
export function bind(signal) {
    const canvas = () => document.querySelector("canvas")
    const proto = GPUCanvasContext.prototype
    const current = proto.getCurrentTexture
    let last, device, frames = 0

    // The browser expires the canvas texture after the frame, so keep a copy.
    proto.getCurrentTexture = function () {
        const texture = current.call(this)
        if (this.canvas !== canvas()) return texture
        device = this.getConfiguration().device
        frames++
        const owner = device
        queueMicrotask(() => {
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
        })
        return texture
    }
    const sleep = time => new Promise(resolve => setTimeout(resolve, time))

    globalThis.gpuViewCheck = {
        sleep,
        frames: () => frames,
        async pixel(x, y) {
            const { owner, copy } = last
            const scale = copy.width / canvas().clientWidth
            const buffer = owner.createBuffer({
                size: 256, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
            })
            const encoder = owner.createCommandEncoder()
            encoder.copyTextureToBuffer(
                { texture: copy, origin: [Math.floor(x * scale), Math.floor(y * scale)] },
                { buffer, bytesPerRow: 256 }, [1, 1])
            owner.queue.submit([encoder.finish()])
            await buffer.mapAsync(GPUMapMode.READ)
            const pixel = Array.from(new Uint8Array(buffer.getMappedRange()).subarray(0, 4))
            buffer.destroy()
            return pixel
        },
        // The longest the page went without running its event loop.
        watch() {
            let longest = 0, previous = performance.now(), running = true
            const channel = new MessageChannel()
            channel.port1.onmessage = () => {
                const now = performance.now()
                longest = Math.max(longest, now - previous)
                previous = now
                if (running) channel.port2.postMessage(0)
            }
            channel.port2.postMessage(0)
            return () => { running = false; return longest }
        },
        loseDevice() { device.destroy() },
        finish(failures) { globalThis.nucleusReport(failures) },
    }
    signal.addEventListener("abort", () => { proto.getCurrentTexture = current }, { once: true })
}
