const canvas = document.querySelector("canvas")
const status = document.querySelector("aside")
let stopped = false
function fail(reason) {
    stopped = true
    console.error(reason?.stack ?? String(reason))
    status.hidden = false
    status.querySelector("p").textContent = String(reason)
}
async function start() {
    const adapter = await navigator.gpu?.requestAdapter({ powerPreference: "high-performance" })
    if (!adapter || adapter.info.isFallbackAdapter) throw Error("Hardware WebGPU unavailable")
    console.log("adapter", adapter.info.vendor, adapter.info.architecture)
    const device = await adapter.requestDevice()
    device.onuncapturederror = (event) => fail(event.error.message)
    device.lost.then((info) => fail("Device lost. " + info.message))
    const { default: create } = await import("./orbit.mjs")
    const app = await create({ preinitializedWebGPUDevice: device, onAbort: fail })
    if (!app._startDrawing(0, 1, 0, 0, 0)) throw Error("Graphite initialization failed")
    const context = canvas.getContext("webgpu")
    let width, height
    const input = []
    let pending = false,
        dirty = true
    function schedule() {
        if (pending || stopped || document.hidden) return
        pending = true
        requestAnimationFrame((time) => render(time).catch(fail))
    }
    async function render(time) {
        if (stopped) return
        if (dirty) {
            dirty = false
            width = Math.max(320, canvas.clientWidth)
            height = canvas.clientHeight
            const scale = Math.min(
                2,
                devicePixelRatio,
                device.limits.maxTextureDimension2D / Math.max(width, height),
            )
            canvas.width = Math.round(width * scale)
            canvas.height = Math.round(height * scale)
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
        const [action, x, y] = input.shift() ?? [0, 0, 0]
        app.target = context.getCurrentTexture()
        let selection
        try {
            selection = app._uiFrame(width, height, time, action, x * width, y * height)
        } finally {
            app.target = null
        }
        if (selection < 0) throw Error("Frame failed " + selection)
        await device.queue.onSubmittedWorkDone()
        while (!stopped && !app._pollDrawing(0))
            await new Promise((resolve) => setTimeout(resolve, 0))
        if (stopped) return
        canvas.dataset.selection = selection
        document.body.dataset.completed = "orbit"
        status.hidden = true
        pending = false
        if (dirty || input.length) schedule()
    }
    for (const [type, action] of Object.entries({
        pointerdown: 1,
        pointerup: 2,
        pointermove: 3,
        pointercancel: 4,
    })) {
        canvas.addEventListener(type, (event) => {
            if (!event.isPrimary || (action === 1 && event.button !== 0)) return
            if (action === 1) {
                canvas.focus({ preventScroll: true })
                canvas.setPointerCapture(event.pointerId)
            }
            const rect = canvas.getBoundingClientRect()
            if (action === 3 && input.at(-1)?.[0] === 3) input.pop()
            input.push([
                action,
                (event.clientX - rect.left) / rect.width,
                (event.clientY - rect.top) / rect.height,
            ])
            schedule()
        })
    }
    // Signed key actions correspond to BrowserScene.dispatch. Positive means key down.
    const keys = [
        "Space",
        "Enter",
        "ArrowLeft",
        "ArrowRight",
        "ArrowUp",
        "ArrowDown",
        "Home",
        "End",
    ]
    for (const type of ["keydown", "keyup"]) {
        canvas.addEventListener(type, (event) => {
            const index = keys.indexOf(event.code)
            if (index < 0 || event.ctrlKey || event.altKey || event.metaKey) return
            event.preventDefault()
            input.push([(10 + index) * (type === "keydown" ? 1 : -1), 0, 0])
            schedule()
        })
    }
    const invalidate = () => {
        dirty = true
        schedule()
    }
    new ResizeObserver(invalidate).observe(canvas)
    document.addEventListener("visibilitychange", invalidate)
    schedule()
}
start().catch(fail)
