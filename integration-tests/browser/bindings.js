// What the checks need from the page: the canvas's pixels, when frames stop,
// how long the page was ever blocked, which shaders drew, and ways to resize
// the canvas and to lose the GPU device.
export function bind(signal) {
    const canvas = () => document.querySelector("canvas")
    let last, device, frames = 0

    // Replace a method for as long as the page runs.
    function intercept(type, name, make) {
        const original = type.prototype[name]
        type.prototype[name] = make(original)
        signal.addEventListener("abort", () => { type.prototype[name] = original }, { once: true })
    }

    // The browser expires the canvas texture after the frame, so keep a copy.
    intercept(GPUCanvasContext, "getCurrentTexture", current => function () {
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
        drawn.add(shaders.get(pipeline))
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

    const images = []
    globalThis.browserCheck = {
        sleep: time => new Promise(resolve => setTimeout(resolve, time)),
        frames: () => frames,
        async pixel(x, y) {
            const scale = last.copy.width / canvas().clientWidth
            const { data } = await read(Math.floor(x * scale), Math.floor(y * scale), 1, 1)
            return Array.from(data)
        },
        // Keep the whole of the last frame, to compare another with.
        async keep() {
            images.push(await read(0, 0, last.copy.width, last.copy.height))
            return images.length - 1
        },
        // In how many pixels two of those differ, by how much and where.
        difference(first, second) {
            const a = images[first], b = images[second]
            if (a.width !== b.width || a.height !== b.height)
                return { pixels: Infinity, most: 255, summary:`${a.width}x${a.height} and ${b.width}x${b.height}` }
            let pixels = 0, most = 0, left = a.width, top = a.height, right = 0, bottom = 0
            for (let i = 0; i < a.data.length; i += 4) {
                let largest = 0
                for (let c = 0; c < 4; c++) largest = Math.max(largest, Math.abs(a.data[i + c] - b.data[i + c]))
                if (!largest) continue
                const x = i / 4 % a.width, y = Math.floor(i / 4 / a.width)
                pixels++
                most = Math.max(most, largest)
                left = Math.min(left, x), top = Math.min(top, y)
                right = Math.max(right, x + 1), bottom = Math.max(bottom, y + 1)
            }
            const summary = `${pixels} pixels by up to ${most}, within (${left}, ${top}) to (${right}, ${bottom})`
            return { pixels, most, summary }
        },
        // The fragment shaders that drew, by the names of their entry points.
        shaders: () => Array.from(drawn).filter(Boolean),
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
        // Give the canvas a size in points, or nothing to have it fill the page.
        resize(width, height) {
            canvas().style.width = width ? width + "px" : ""
            canvas().style.height = height ? height + "px" : ""
        },
        loseDevice() { device.destroy() },
        finish(failures) { globalThis.nucleusReport(failures) },
    }
}
