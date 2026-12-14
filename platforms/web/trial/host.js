const probe = location.hash.slice(1)
const ui = !!document.querySelector("script[data-ui]")
const single = probe && !["motion", "land", "reference"].includes(probe)
const stages = ["import", "layout", "sky", "images", "glass"]
const canvas = document.querySelector("canvas"),
    status = document.querySelector("aside")
let stopped = false
function fail(reason) {
    stopped = true
    status.hidden = false
    canvas.hidden = true
    canvas.style.display = "none"
    status.querySelector("p").textContent = String(reason)
    console.error("Studio failed", String(reason))
}
async function start() {
    const adapter = await navigator.gpu?.requestAdapter({ powerPreference: "high-performance" })
    if (!adapter || adapter.info.isFallbackAdapter)
        throw Error("Hardware WebGPU is unavailable in this browser.")
    if (probe) {
        console.log(
            "adapter",
            probe,
            adapter.info.vendor,
            adapter.info.architecture,
            adapter.info.description,
            navigator.gpu.getPreferredCanvasFormat(),
        )
        if (adapter.info.vendor !== "nvidia") throw Error("Unexpected adapter")
    }
    const device = await adapter.requestDevice()
    if (probe) console.log("device ready", probe)
    if (probe === "adapter") {
        status.hidden = true
        return
    }
    device.lost.then((info) => fail("GPU device lost. Reload to rebuild. " + info.message))
    device.onuncapturederror = (e) => fail(e.error.message)
    const context = canvas.getContext("webgpu")
    let w, h
    if (probe === "clear" || probe === "copy") {
        await new Promise(requestAnimationFrame)
        layout()
        const target = context.getCurrentTexture()
        const encoder = device.createCommandEncoder()
        const source =
            probe === "copy"
                ? device.createTexture({
                      size: [target.width, target.height],
                      format: target.format,
                      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
                  })
                : target
        encoder
            .beginRenderPass({
                colorAttachments: [
                    {
                        view: source.createView(),
                        loadOp: "clear",
                        storeOp: "store",
                        clearValue: [0.125, 0.25, 0.5, 1],
                    },
                ],
            })
            .end()
        if (source !== target)
            encoder.copyTextureToTexture({ texture: source }, { texture: target }, [
                target.width,
                target.height,
            ])
        device.queue.submit([encoder.finish()])
        console.log("submitted", probe)
        await device.queue.onSubmittedWorkDone()
        if (!stopped) {
            document.body.dataset.completed = probe
            status.hidden = true
        }
        return
    }
    const level = single ? stages.indexOf(probe) : stages.indexOf("glass")
    if (level < 0) throw Error("Unknown stage")
    const { default: createStudio } = await import(ui ? "./land.mjs" : "./showcase.mjs")
    const studio = await createStudio({ preinitializedWebGPUDevice: device, onAbort: fail })
    if (!studio._startDrawing(0, 1, 0, 0, 0)) throw Error("Graphite initialization failed")
    studio._contextBytes(128 * 1024 * 1024)
    studio._recorderBytes(64 * 1024 * 1024)
    const data = ui ? 0 : studio._malloc(40)
    if (!ui && !data) throw Error("Could not allocate input")
    let x = -1,
        y = -1,
        last = 0,
        statsTime = 0,
        frames = 0,
        cpu = 0,
        queue = 0,
        fps = 0,
        submitted = 0,
        wait = 0,
        flags = 0
    let busy = false,
        scheduled = false,
        dirty = true,
        actions = []
    function layout() {
        w = Math.max(360, Math.min(1460, innerWidth))
        h =
            w < 860
                ? Math.min(490, (w - 32) * 1.05) + 730
                : Math.max(694, Math.min(1000, innerHeight))
        const zoom = Math.min(1, innerWidth / w)
        canvas.style.width = w * zoom + "px"
        canvas.style.height = h * zoom + "px"
        const scale = Math.min(
            devicePixelRatio * zoom,
            2,
            device.limits.maxTextureDimension2D / Math.max(w, h),
        )
        canvas.width = Math.round(w * scale)
        canvas.height = Math.round(h * scale)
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
    function schedule() {
        if (busy || scheduled || stopped || document.hidden) return
        scheduled = true
        requestAnimationFrame((t) => render(t).catch(fail))
    }
    async function render(t) {
        scheduled = false
        if (stopped) return
        busy = true
        if (dirty) {
            layout()
            dirty = false
        }
        const [action, px, py] = actions.shift() || [0, x, y]
        const dt = last ? Math.min(0.08, Math.max(0, (t - last) / 1000)) : 0
        last = t
        const memory = (studio._contextBytes(0) + studio._recorderBytes(0)) / 1e6
        if (ui) studio._reportUI(fps, cpu, queue, memory)
        else {
            // Swift and C++ consume ShowInput synchronously. Reacquire the view after heap growth.
            new Float32Array(studio.HEAPU8.buffer, data, 9).set([
                w,
                h,
                dt,
                px,
                py,
                fps,
                cpu,
                queue,
                memory,
            ])
            new Int32Array(studio.HEAPU8.buffer, data + 36, 1)[0] = action
        }
        const begin = performance.now()
        studio.target = context.getCurrentTexture()
        try {
            flags = ui
                ? studio._uiFrame(w, h, single ? 0 : t, action, px, py)
                : studio._showFrame(data, level)
        } finally {
            studio.target = null
        }
        if (flags < 0) throw Error("Frame failed (" + flags + ")")
        if (single) console.log("submitted", probe)
        const sent = performance.now()
        if (ui && flags & 4) fullscreen().catch(console.warn)
        canvas.style.cursor = flags & 1 ? "pointer" : "default"
        await device.queue.onSubmittedWorkDone()
        const done = performance.now()
        while (!stopped && !studio._pollDrawing(0)) await new Promise((r) => setTimeout(r, 0))
        if (stopped) return
        if (!statsTime || t - statsTime > 1500) {
            statsTime = t
            frames = 0
            submitted = 0
            wait = 0
        } else {
            frames++
            submitted += sent - begin
            wait += done - sent
            if (t - statsTime >= 600) {
                fps = (1000 * frames) / (t - statsTime)
                cpu = submitted / frames
                queue = wait / frames
                statsTime = t
                frames = 0
                submitted = 0
                wait = 0
            }
        }
        if (probe) document.body.dataset.completed = probe
        if (ui) canvas.dataset.selection = flags >> 3
        status.hidden = true
        if (single) return
        busy = false
        if (!(flags & 2) || actions.length || dirty || px !== x || py !== y) schedule()
    }
    function point(e) {
        const rect = canvas.getBoundingClientRect()
        x = ((e.clientX - rect.left) * w) / rect.width
        y = ((e.clientY - rect.top) * h) / rect.height
    }
    const fullscreen = () =>
        document.fullscreenElement
            ? document.exitFullscreen()
            : document.documentElement.requestFullscreen()
    function send(action) {
        actions.push([action, x, y])
        schedule()
    }
    canvas.onpointerdown = (e) => {
        if (!e.isPrimary || e.button !== 0 || !w) return
        point(e)
        const pad = w < 860 ? 16 : 34
        if (!ui && Math.abs(x - w + pad + 17) < 20 && Math.abs(y - (w < 860 ? 37 : 47)) < 20) {
            fullscreen()
            return
        }
        canvas.setPointerCapture(e.pointerId)
        send(1)
    }
    canvas.onpointermove = (e) => {
        if (e.isPrimary && w) {
            point(e)
            if (ui) {
                if (actions.at(-1)?.[0] === 3) actions.pop()
                send(3)
            }
            schedule()
        }
    }
    canvas.onpointerup = canvas.onpointercancel = (e) => {
        if (e.isPrimary) {
            point(e)
            send(ui && e.type === "pointercancel" ? 4 : 2)
        }
    }
    canvas.onpointerleave = () => {
        x = y = -1
        if (ui) send(3)
        schedule()
    }
    window.addEventListener("keydown", (e) => {
        if (e.ctrlKey || e.metaKey || e.altKey || e.repeat) return
        const key = e.key.toLowerCase()
        if (!ui && key === "f") fullscreen()
        const action = (
            ui
                ? { " ": 10, arrowleft: 11, arrowright: 12, g: 13, r: 14, f: 15 }
                : { arrowleft: 4, arrowright: 5, " ": 6, r: 7, g: 8 }
        )[key]
        if (action) {
            e.preventDefault()
            send(action)
        }
    })
    window.addEventListener("resize", () => {
        dirty = true
        schedule()
    })
    document.addEventListener("visibilitychange", () => {
        last = 0
        schedule()
    })
    schedule()
}
start().catch(fail)
