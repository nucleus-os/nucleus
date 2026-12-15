// Select and verify the hardware adapter for the trial.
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
