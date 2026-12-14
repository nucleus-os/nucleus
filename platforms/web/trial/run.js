const now = () => performance.now()
const check = (ok, reason) => {
    if (!ok) throw Error(reason)
}
const log = (data) => console.log(JSON.stringify(data))

async function run(generation) {
    const start = now()
    const adapter = await navigator.gpu?.requestAdapter({ powerPreference: "high-performance" })
    check(adapter, "no WebGPU adapter")
    const { vendor, architecture, description, device: id, isFallbackAdapter } = adapter.info
    log({ vendor, architecture, description, id, isFallbackAdapter })
    check(
        vendor === "nvidia" && description === expectedGPU && isFallbackAdapter === false,
        "unqualified adapter",
    )
    const timestamps = adapter.features.has("timestamp-query")
    const device = await adapter.requestDevice({
        requiredFeatures: timestamps ? ["timestamp-query"] : [],
    })
    device.onuncapturederror = (e) => console.error("TRIAL FAIL", e.error.message)
    const ready = now()
    const metrics = {}
    const restore = []
    const count = (name, n = 1) => (metrics[name] = (metrics[name] || 0) + n)
    const observe = (type, method, measure) => {
        const original = type.prototype[method]
        restore.push(() => {
            type.prototype[method] = original
        })
        type.prototype[method] = function (...args) {
            count(method)
            measure?.(...args)
            return original.apply(this, args)
        }
    }
    for (const method of [
        "createTexture",
        "createShaderModule",
        "createRenderPipeline",
        "createRenderPipelineAsync",
        "createComputePipeline",
    ])
        observe(GPUDevice, method)
    observe(GPUDevice, "createBuffer", (d) => count("bufferBytes", d.size))
    for (const method of ["copyBufferToTexture", "copyTextureToTexture", "copyTextureToBuffer"])
        observe(GPUCommandEncoder, method, (src, dst, size) => {
            const [w, h] = Array.isArray(size) ? size : [size.width, size.height]
            count(method + "Texels", w * h)
            if (method === "copyBufferToTexture") count("upload_" + dst.texture.format, w * h)
        })
    observe(GPUQueue, "submit")
    observe(GPUQueue, "writeTexture", (dst, data) => count("textureSourceBytes", data.byteLength))
    observe(GPUQueue, "writeBuffer", (dst, offset, data, start = 0, n) =>
        count(
            "bufferWriteBytes",
            n === undefined
                ? data.byteLength - start * (data.BYTES_PER_ELEMENT || 1)
                : n * (data.BYTES_PER_ELEMENT || 1),
        ),
    )
    let queries = 0
    const querySet = timestamps && device.createQuerySet({ type: "timestamp", count: 64 })
    const resolve =
        timestamps &&
        device.createBuffer({ size: 512, usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC })
    const times =
        timestamps &&
        device.createBuffer({ size: 512, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST })
    if (timestamps)
        for (const method of ["beginRenderPass", "beginComputePass"])
            observe(GPUCommandEncoder, method, (d) => {
                check(queries < 64 && !d.timestampWrites, "query capacity")
                d.timestampWrites = {
                    querySet,
                    beginningOfPassWriteIndex: queries++,
                    endOfPassWriteIndex: queries++,
                }
            })
    let draw,
        api,
        crossings = 0
    const canvasOnly = mode === "graphite"
    if (mode !== "direct") {
        const file = mode === "single" ? "single" : "draw"
        const factory = (await import("/" + file + ".mjs")).default
        const module = await WebAssembly.compileStreaming(fetch("/" + file + ".wasm"))
        draw = await factory({
            preinitializedWebGPUDevice: device,
            instantiateWasm(imports, receive) {
                // Emscripten aliases env and wasi_snapshot_preview1 to one object.
                for (const ns of new Set(Object.values(imports)))
                    for (const [name, fn] of Object.entries(ns)) {
                        if (typeof fn === "function")
                            ns[name] = (...args) => {
                                crossings++
                                return fn(...args)
                            }
                    }
                WebAssembly.instantiate(module, imports)
                    .then((obj) => receive(obj, module))
                    .catch((e) => console.error("TRIAL FAIL", String(e)))
                return {}
            },
        })
        check(draw._startDrawing(), "Dawn context or shaping")
    }
    if (mode === "single")
        api = { submitFrame: draw._submitFrame, completeFrame: draw._completeFrame, batch: draw._batch }
    else if (!canvasOnly) {
        instance = (
            await WebAssembly.instantiateStreaming(fetch("/swift.wasm"), {
                wasi_snapshot_preview1: runtime,
            })
        ).instance
        api = instance.exports
        api._initialize()
    }
    const swift = now()
    const serial = api ? api.submitFrame() : 1
    check(serial, "missing submission")
    const format = "rgba8unorm"
    const shader = device.createShaderModule({
        code: `
        @group(0) @binding(0) var src: texture_2d<f32>;
        @vertex fn vs(@builtin(vertex_index) i:u32)->@builtin(position) vec4f {
            var v = array(vec2f(-1,-1), vec2f(3,-1), vec2f(-1,3));
            return vec4f(v[i],0,1);
        }
        @fragment fn fs(@builtin(position) p:vec4f)->@location(0) vec4f {
            return textureLoad(src,vec2i(p.xy)%vec2i(textureDimensions(src)),0);
        }`,
    })
    const blend = { srcFactor: "one", dstFactor: "one-minus-src-alpha" }
    const pipeline =
        !canvasOnly &&
        (await device.createRenderPipelineAsync({
            layout: "auto",
            vertex: { module: shader },
            fragment: { module: shader, targets: [{ format, blend: { color: blend, alpha: blend } }] },
        }))
    const compiled = now()
    let binding, texture
    if (!draw) {
        texture = device.createTexture({
            format,
            size: [1, 1],
            usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
        })
        binding = device.createBindGroup({
            layout: pipeline.getBindGroupLayout(0),
            entries: [{ binding: 0, resource: texture.createView() }],
        })
    }
    const buffer = device.createBuffer({
        size: 256,
        usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
    })
    for (const scale of [1, 2]) {
        const canvas = document.createElement("canvas")
        document.body.replaceChildren(canvas)
        const batch = api ? api.batch(scale) : 0x80800000 + scale * 0x608
        canvas.width = (batch & 255) * 16
        canvas.height = ((batch >>> 8) & 255) * 16
        const context = canvas.getContext("webgpu")
        context.configure({
            device,
            format,
            alphaMode: "premultiplied",
            usage:
                GPUTextureUsage.RENDER_ATTACHMENT |
                GPUTextureUsage.COPY_SRC |
                (canvasOnly ? GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST : 0),
        })
        const costs = []
        const shared =
            draw && !canvasOnly
                ? device.createTexture({
                      format,
                      size: [canvas.width, canvas.height],
                      usage:
                          GPUTextureUsage.RENDER_ATTACHMENT |
                          GPUTextureUsage.TEXTURE_BINDING |
                          GPUTextureUsage.COPY_SRC |
                          GPUTextureUsage.COPY_DST,
                  })
                : null
        const group = shared
            ? device.createBindGroup({
                  layout: pipeline.getBindGroupLayout(0),
                  entries: [{ binding: 0, resource: shared.createView() }],
              })
            : binding
        const bytes = canvas.width * canvas.height * 4
        const marker = device.createBuffer({
            size: bytes,
            usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
        })
        const reference =
            draw &&
            new Uint8Array(await (await fetch(scale === 1 ? "/one.rgba" : "/two.rgba")).arrayBuffer())
        const frames = generation === 1 ? 32 : 1
        for (let i = 0; i < frames; i++) {
            crossings = 0
            queries = 0
            const begin = now()
            const current = canvasOnly && context.getCurrentTexture()
            if (draw) {
                draw.target = shared || current
                check(
                    mode === "single" ? draw._render(scale) : draw._draw(api ? api.batch(scale) : batch),
                    "Graphite draw",
                )
                draw.target = null
            } else {
                const size = api.batch(scale)
                device.queue.writeTexture(
                    { texture },
                    new Uint8Array([(size >>> 16) & 255, 0, 0, size >>> 24]),
                    {},
                    [1, 1],
                )
            }
            const target = current || context.getCurrentTexture()
            const encoder = device.createCommandEncoder()
            if (!canvasOnly) {
                const pass = encoder.beginRenderPass({
                    colorAttachments: [
                        {
                            view: target.createView(),
                            loadOp: "clear",
                            clearValue: [0, 0, 1, 1],
                            storeOp: "store",
                        },
                    ],
                })
                pass.setPipeline(pipeline)
                pass.setBindGroup(0, group)
                pass.draw(3)
                pass.end()
            }
            const sample = i === 0 || i === 31
            if (sample)
                encoder.copyTextureToBuffer({ texture: target }, { buffer, bytesPerRow: 256 }, [1, 1])
            if (sample && draw)
                encoder.copyTextureToBuffer(
                    { texture: shared || target },
                    { buffer: marker, bytesPerRow: canvas.width * 4 },
                    [canvas.width, canvas.height],
                )
            if (timestamps) {
                encoder.resolveQuerySet(querySet, 0, queries, resolve, 0)
                encoder.copyBufferToBuffer(resolve, 0, times, 0, queries * 8)
            }
            device.queue.submit([encoder.finish()])
            const submitted = now()
            const done = device.queue.onSubmittedWorkDone()
            if (i === frames - 1) canvas.remove()
            await done
            const completed = now()
            if (draw)
                while (!draw._pollDrawing(0)) await new Promise((resolve) => setTimeout(resolve, 0))
            let gpu = 0
            if (timestamps) {
                await times.mapAsync(GPUMapMode.READ)
                const ticks = new BigUint64Array(times.getMappedRange())
                for (let j = 0; j < queries; j += 2) gpu += Number(ticks[j + 1] - ticks[j]) / 1e6
                times.unmap()
            }
            if (sample) {
                await buffer.mapAsync(GPUMapMode.READ)
                const pixel = [...new Uint8Array(buffer.getMappedRange(), 0, 4)]
                buffer.unmap()
                if (draw) {
                    await marker.mapAsync(GPUMapMode.READ)
                    const pixels = new Uint8Array(marker.getMappedRange())
                    const offset = (72 * scale * canvas.width + 104 * scale) * 4
                    const green = [...pixels.slice(offset, offset + 4)]
                    check(reference.length === pixels.length, "reference extent")
                    let sum = 0,
                        max = 0,
                        different = 0
                    for (let j = 0; j < pixels.length; j++) {
                        const diff = Math.abs(reference[j] - pixels[j])
                        sum += diff
                        max = Math.max(max, diff)
                        if (diff > 8) different++
                    }
                    log({ mae: sum / bytes, max, different, bytes })
                    check(sum / bytes < 5, "raster divergence")
                    marker.unmap()
                    check(green.join() === "0,255,0,255", "effect mismatch " + green)
                }
                log({
                    mode,
                    generation,
                    scale,
                    i,
                    pixel,
                    crossings,
                    submitted: submitted - start,
                    completed: completed - start,
                })
                check(pixel.join() === (canvasOnly ? "128,0,0,128" : "128,0,127,255"), "blend mismatch")
            } else costs.push([submitted - begin, completed - begin, gpu])
        }
        const mean = (k) => costs.reduce((s, c) => s + c[k], 0) / costs.length
        if (costs.length)
            log({
                scale,
                cpu: mean(0),
                queueInclusive: mean(1),
                gpuPasses: timestamps ? mean(2) : null,
                queries,
                metrics,
            })
        shared?.destroy()
        marker.destroy()
        context.unconfigure()
    }
    if (draw) {
        const live = draw._allocatedBytes()
        check(draw._pollDrawing(1), "unfinished work")
        log({ live, afterClose: draw._allocatedBytes() })
        if (generation === 1) {
            const cost = (imported) => {
                const start = now()
                check(draw._crossingCost(imported, 100000) === 100000, "bridge arithmetic")
                return now() - start
            }
            const before = crossings
            const local = cost(0),
                imported = cost(1)
            log({ local, imported, calls: crossings - before })
            check(crossings - before === 100000, "missing bridge calls")
        }
    }
    api?.completeFrame(serial)
    log({
        device: ready - start,
        swift: swift - ready,
        pipelineAndPrepare: compiled - swift,
        memory: instance?.exports.memory.buffer.byteLength,
        heap: draw?.HEAPU8.length,
        output: new TextDecoder().decode(new Uint8Array(stdout)),
    })
    for (const reset of restore) reset()
    if (generation === 1) {
        device.pushErrorScope("validation")
        const bad = device.createShaderModule({ code: "@vertex fn broken(" })
        check(
            (await bad.getCompilationInfo()).messages.some((m) => m.type === "error"),
            "missing diagnostics",
        )
        let rejected = false
        try {
            await device.createRenderPipelineAsync({ layout: "auto", vertex: { module: bad } })
        } catch (e) {
            rejected = e instanceof GPUPipelineError
        }
        check(
            rejected && (await device.popErrorScope()) instanceof GPUValidationError,
            "missing pipeline failure",
        )
    }
    device.destroy()
    check((await device.lost).reason === "destroyed", "unexpected loss")
}
run(1)
    .then(() => run(2))
    .then(() => console.log("TRIAL PASS"))
    .catch((e) => console.error("TRIAL FAIL", String(e), e.stack))
