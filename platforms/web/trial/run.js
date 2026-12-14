import { hardwareDevice } from "./gpu.js"

const now = () => performance.now()
const check = (ok, reason) => {
    if (!ok) throw Error(reason)
}
const log = (data) => console.log(JSON.stringify(data))

const compare = /Bound|Analytic|Tiles|Compact/.test(mode)
const motion = mode.endsWith("Motion")
const baseline = new Map()
const hashes = new Map()
async function verifyStream(device, draw) {
    const size = [50, 20]
    const target = device.createTexture({
        size,
        format: "rgba8unorm",
        usage:
            GPUTextureUsage.RENDER_ATTACHMENT |
            GPUTextureUsage.COPY_SRC |
            GPUTextureUsage.TEXTURE_BINDING |
            GPUTextureUsage.COPY_DST,
    })
    const read = device.createBuffer({
        size: 256 * 20,
        usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST,
    })
    const reference = new Uint8Array(await (await fetch("/stream.rgba")).arrayBuffer())
    check(reference.length === 4000, "stream reference size")
    draw.target = target
    try {
        check(draw._streamFrame(), "frame stream submission")
    } finally {
        draw.target = null
    }
    const encoder = device.createCommandEncoder()
    encoder.copyTextureToBuffer({ texture: target }, { buffer: read, bytesPerRow: 256 }, size)
    device.queue.submit([encoder.finish()])
    await read.mapAsync(GPUMapMode.READ)
    const pixels = new Uint8Array(read.getMappedRange())
    const counts = { external: 0, paint: 0, clear: 0 }
    const errors = { ...counts },
        peaks = { ...counts }
    for (let y = 0; y < 20; y++)
        for (let x = 0; x < 50; x++) {
            const region =
                y < 4 || y >= 16
                    ? "clear"
                    : (x >= 2 && x < 18) || x >= 42
                      ? "external"
                      : x >= 22 && x < 38
                        ? "paint"
                        : "clear"
            for (let i = 0; i < 4; i++) {
                const delta = Math.abs(pixels[256 * y + 4 * x + i] - reference[200 * y + 4 * x + i])
                counts[region]++
                errors[region] += delta
                peaks[region] = Math.max(peaks[region], delta)
            }
        }
    read.unmap()
    read.destroy()
    target.destroy()
    for (const region of Object.keys(counts)) errors[region] /= counts[region]
    log({ stream: errors, peaks })
    check(!peaks.clear && !peaks.external && peaks.paint <= 1, "frame stream pixel mismatch")
}
// Exercise the interactive adapter without exhausting memory on the host.
// Destroy the first device while a pipeline is still being initialized.
async function startupFailures() {
    const lost = Promise.withResolvers()
    const fail = (message) => lost.reject(Error(message))
    const device = await hardwareDevice("startup", fail, (owner, info) =>
        lost.resolve({ owner, info }),
    )
    const shader = device.createShaderModule({
        code: "@compute @workgroup_size(1) fn main() {}",
    })
    const pending = device.createComputePipelineAsync({
        layout: "auto",
        compute: { module: shader },
    })
    const outcome = pending.then(
        () => "discarded",
        (error) => {
            check(error instanceof GPUPipelineError, "unexpected initialization failure")
            return error.reason
        },
    )
    device.destroy()
    const { owner, info } = await lost.promise
    check(owner === device && info.reason === "destroyed", "startup loss")
    log({ startupPipeline: await outcome })
    let failure
    const next = await hardwareDevice(
        "replacement",
        (message) => (failure = message),
        () => {},
    )
    next.dispatchEvent(
        new GPUUncapturedErrorEvent("uncapturederror", {
            error: new GPUOutOfMemoryError("injected allocation failure"),
        }),
    )
    check(failure === "injected allocation failure", "lost allocation error")
    next.destroy()
    await next.lost
}
async function run(generation) {
    if (mode === "direct" && generation === 1) {
        await startupFailures()
        const rejected = await navigator.gpu.requestAdapter()
        check(rejected && !rejected.info.isFallbackAdapter, "missing control adapter")
        let refused = false
        try {
            await rejected.requestDevice({
                requiredLimits: {
                    maxTextureDimension2D: rejected.limits.maxTextureDimension2D + 1,
                },
            })
        } catch (error) {
            refused = error.name === "OperationError"
        }
        check(refused, "device accepted excessive limit")
    }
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
    const textures = new Map()
    observe(GPUDevice, "createTexture", ({ size, format, sampleCount = 1, usage, label }) => {
        const [w, h] = Array.isArray(size) ? size : [size.width, size.height]
        const key = [w, h, format, sampleCount, usage, label].join("/")
        textures.set(key, (textures.get(key) || 0) + 1)
    })
    for (const method of [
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
    const capacity = compare ? 256 : 64
    const querySet = timestamps && device.createQuerySet({ type: "timestamp", count: capacity })
    const resolve =
        timestamps &&
        device.createBuffer({
            size: capacity * 8,
            usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC,
        })
    const times =
        timestamps &&
        device.createBuffer({
            size: capacity * 8,
            usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST,
        })
    if (timestamps)
        for (const method of ["beginRenderPass", "beginComputePass"])
            observe(GPUCommandEncoder, method, (d) => {
                check(queries < capacity && !d.timestampWrites, "query capacity")
                d.timestampWrites = {
                    querySet,
                    beginningOfPassWriteIndex: queries++,
                    endOfPassWriteIndex: queries++,
                }
            })
    let draw,
        api,
        crossings = 0
    const canvasPath = mode.startsWith("canvas")
    const hybrid = mode.startsWith("hybrid")
    const large = canvasPath || hybrid || mode === "control"
    const canvasOnly = mode === "graphite" || canvasPath
    const browser = mode === "upstream" || canvasPath || hybrid
    const integrated = browser || mode === "single"
    if (mode !== "direct" && mode !== "control") {
        const file = browser ? "browser" : integrated ? "single" : "draw"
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
        const selected = (name) => Number(generation !== 0 && mode.includes(name))
        const compact = selected("Compact")
        const width = compact ? 1024 : selected("Tiles") ? 2048 : 0
        const step = motion ? [16, 1, 0][generation] : 0
        check(
            draw._startDrawing(
                compact || selected("Bound"),
                selected("Analytic"),
                width,
                step,
                selected("Text"),
            ),
            "Dawn context or shaping",
        )
        if (compact || (motion && generation !== 0)) {
            draw._contextBytes(128 * 1024 * 1024)
            draw._recorderBytes(64 * 1024 * 1024)
        }
        if (mode.endsWith("512")) draw._recorderBytes(512 * 1024 * 1024)
        if (mode.endsWith("Context")) draw._contextBytes(512 * 1024 * 1024)
        if (mode.endsWith("768")) draw._contextBytes(768 * 1024 * 1024)
    }
    if (integrated)
        api = {
            submitFrame: draw._submitFrame,
            completeFrame: draw._completeFrame,
            batch: draw._batch,
        }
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
    if (mode === "upstream") await verifyStream(device, draw)
    if (browser && generation === 2) {
        check(draw._serviceJob(0) === 0, "enqueue")
        const turn = () => new Promise((resolve) => setTimeout(resolve, 0))
        await turn()
        check(draw._serviceJob(1) === 0, "suspend")
        const old = draw.HEAPU8
        const before = old.length
        const address = draw._malloc(before)
        check(address && !old.byteLength && draw.HEAPU8.length > before, "growth")
        draw._free(address)
        await turn()
        check(draw._serviceJob(2) === 0, "resume")
        await turn()
        const result = draw._serviceJob(3)
        log({ before, after: draw.HEAPU8.length, result })
        check(result === 42, "task progress")
    }
    const format = "rgba8unorm"
    const shader = device.createShaderModule({
        code: await (await fetch(new URL("./blend.wgsl", import.meta.url))).text(),
    })
    const blend = { srcFactor: "one", dstFactor: "one-minus-src-alpha" }
    const pipeline =
        !canvasOnly &&
        (await device.createRenderPipelineAsync({
            layout: "auto",
            vertex: { module: shader },
            fragment: {
                module: shader,
                targets: [{ format, blend: { color: blend, alpha: blend } }],
            },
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
    for (const scale of motion && generation === 1 ? [1, 2, 1] : [1, 2]) {
        textures.clear()
        const canvas = document.createElement("canvas")
        document.body.replaceChildren(canvas)
        const batch = api ? api.batch(scale) : 0x80800000 + scale * 0x608
        canvas.width = (batch & 255) * (large ? 240 : 16)
        canvas.height = ((batch >>> 8) & 255) * (large ? 180 : 16)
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
        const name = (large ? ["hd", "uhd"] : ["one", "two"])[scale - 1]
        const readReference = async (suffix) => {
            const pixels = new Uint8Array(
                await (await fetch("/" + name + suffix + ".rgba")).arrayBuffer(),
            )
            check(pixels.length === bytes, "reference extent")
            return pixels
        }
        const reference = draw && (await readReference(""))
        const moved = motion && (await readReference("-motion"))
        const frames = generation === 1 ? 32 : generation === 0 && motion ? 2 : 1
        for (let i = 0; i < frames; i++) {
            crossings = 0
            queries = 0
            const begin = now()
            const current = canvasOnly && context.getCurrentTexture()
            if (draw) {
                draw.target = shared || current
                check(
                    integrated ? draw._render(scale) : draw._draw(api ? api.batch(scale) : batch),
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
                            clearValue: hybrid ? [0, 0, 0, 0] : [0, 0, 1, 1],
                            storeOp: "store",
                        },
                    ],
                })
                pass.setPipeline(pipeline)
                pass.setBindGroup(0, group)
                pass.draw(3)
                pass.end()
            }
            const sample = generation === 0 || i === 0 || i === 31 || (motion && i === 16)
            if (sample)
                encoder.copyTextureToBuffer(
                    { texture: target },
                    { buffer, bytesPerRow: 256 },
                    [1, 1],
                )
            if (sample && draw)
                encoder.copyTextureToBuffer(
                    { texture: large ? target : shared || target },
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
                    const offset =
                        (canvas.height * 0.75 * canvas.width + (canvas.width * 104) / 128) * 4
                    const green = [...pixels.slice(offset, offset + 4)]
                    const moving = motion && (generation === 0 ? i === 1 : i === 16)
                    const key = scale + (moving ? "-moving" : "-static")
                    if (generation === 0) baseline.set(key, pixels.slice())
                    const targetPixels = moving ? moved : reference
                    if (compare && generation !== 0) {
                        const original = baseline.get(key)
                        let changed = 0,
                            overOne = 0,
                            worst = 0,
                            peak = 0,
                            seam = 0
                        for (let j = 0; j < bytes; j++) {
                            const delta = Math.abs(original[j] - pixels[j])
                            if (!delta) continue
                            changed++
                            const px = (j >> 2) % canvas.width,
                                py = Math.floor((j >> 2) / canvas.width)
                            if (
                                scale === 2 &&
                                mode.includes("Compact") &&
                                ((px > 0 && (px % 1024 === 0 || px % 1024 === 1023)) ||
                                    (py > 0 && (py % 1024 === 0 || py % 1024 === 1023)))
                            )
                                seam++
                            if (delta > 1) overOne++
                            if (delta > worst) {
                                worst = delta
                                peak = j
                            }
                        }
                        log({ scale, moving, changed, overOne, worst, peak, seam })
                        if (mode.includes("Compact")) {
                            const limit = scale === 1 ? 0 : moving ? 19 : 16
                            check(
                                !seam && changed <= limit && overOne <= 4 && worst <= 64,
                                "tile coverage regression",
                            )
                        }
                    }
                    let peak = 0,
                        sum = 0,
                        max = 0,
                        different = 0
                    for (let j = 0; j < pixels.length; j++) {
                        const diff = Math.abs(targetPixels[j] - pixels[j])
                        sum += diff
                        if (diff > max) {
                            max = diff
                            peak = j
                        }
                        if (diff > 8) different++
                    }
                    const digest = crypto.subtle.digest("SHA-256", pixels)
                    const x = (peak >> 2) % canvas.width,
                        y = Math.floor((peak >> 2) / canvas.width)
                    const stats = {
                        mae: sum / bytes,
                        max,
                        different,
                        bytes,
                        x,
                        y,
                        channel: peak % 4,
                    }
                    check(sum / bytes < 5, "raster divergence")
                    marker.unmap()
                    const sha256 = new Uint8Array(await digest).toHex()
                    log({ ...stats, moving, sha256 })
                    if (generation && mode.includes("Text")) {
                        if (moving)
                            check(hashes.get(scale + "-static") !== sha256, "missing motion")
                        if (hashes.has(key))
                            check(hashes.get(key) === sha256, "unstable pixels " + key)
                        hashes.set(key, sha256)
                    }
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
                check(
                    pixel.join() === (canvasOnly || hybrid ? "128,0,0,128" : "128,0,127,255"),
                    "blend mismatch",
                )
            } else costs.push([submitted - begin, completed - begin, gpu])
        }
        const mean = (k) => costs.reduce((s, c) => s + c[k], 0) / costs.length
        const sorted = costs.map((c) => c[1]).sort((a, b) => a - b)
        if (costs.length)
            log({
                scale,
                width: canvas.width,
                height: canvas.height,
                cpu: mean(0),
                queueInclusive: mean(1),
                queueMedian:
                    (sorted[Math.floor((sorted.length - 1) / 2)] +
                        sorted[Math.floor(sorted.length / 2)]) /
                    2,
                queueP95: sorted[Math.ceil(sorted.length * 0.95) - 1],
                recorderBytes: draw?._recorderBytes?.(0),
                contextBytes: draw?._contextBytes?.(0),
                textures: Object.fromEntries(textures),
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
    if (mode === "direct" && generation === 1) {
        const reported = Promise.withResolvers()
        device.onuncapturederror = (event) => {
            event.preventDefault()
            log({ uncaptured: event.error.message })
            reported.resolve(event.error)
        }
        device.createBuffer({ size: 4, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.STORAGE })
        await device.queue.onSubmittedWorkDone()
        check((await reported.promise) instanceof GPUValidationError, "uncaptured validation error")
        device.onuncapturederror = (e) => console.error("TRIAL FAIL", e.error.message)
    }
    // Invalidate the owner while an upload and a map request are outstanding.
    // A successful late map is just as stale as a rejection.
    const pending = device.createBuffer({
        size: 4096,
        usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
    })
    device.queue.writeBuffer(pending, 0, new Uint8Array(4096))
    let invalidated = false
    const settlement = pending.mapAsync(GPUMapMode.READ).then(
        () => {
            check(invalidated, "synchronous map")
            pending.unmap()
            return "discarded"
        },
        (e) => {
            check(
                invalidated && ["AbortError", "OperationError"].includes(e.name),
                "unexpected map rejection " + e,
            )
            return e.name
        },
    )
    invalidated = true
    device.destroy()
    check((await device.lost).reason === "destroyed", "unexpected loss")
    log({ pendingMap: await settlement })
    pending.destroy()
}
Promise.resolve()
    .then(() => compare && run(0))
    .then(() => run(1))
    .then(() => run(2))
    .then(() => console.log("TRIAL PASS"))
    .catch((e) => console.error("TRIAL FAIL", String(e), e.stack))
