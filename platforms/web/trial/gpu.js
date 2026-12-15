// Shared presentation policy for interactive trials. The measurement
// harness instruments its own device and request options separately.
export async function hardwareDevice(probe, fail, lost) {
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

    device.lost.then((info) => {
        if (lost) lost(device, info)
        else fail("GPU device lost. Reload to rebuild. " + info.message)
    })
    device.onuncapturederror = (e) => fail(e.error.message)
    return device
}

export function beginDrawing(app, { analytic = true, tileWidth = 0 }) {
    if (!app._startDrawing(0, Number(analytic), tileWidth, 0, 0))
        throw Error("Graphite initialization failed")
}

export async function startGraphite(module, device, fail, options = {}, drawing = {}) {
    const { default: create } = await import(module)
    const app = await create({ ...options, preinitializedWebGPUDevice: device, onAbort: fail })
    beginDrawing(app, drawing)
    if (app._closeUI) {
        window.addEventListener("pagehide", (event) => {
            if (!event.persisted && !app._closeUI()) fail("Scene teardown failed")
        })
    }
    return app
}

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

export async function complete(device, app, stopped, hasLaterWork = () => false) {
    await device.queue.onSubmittedWorkDone()
    const done = performance.now()
    while (!stopped() && !app._pollDrawing(0) && !hasLaterWork())
        await new Promise((r) => setTimeout(r, 0))
    return done
}
