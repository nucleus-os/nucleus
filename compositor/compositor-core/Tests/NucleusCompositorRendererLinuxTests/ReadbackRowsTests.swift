import NucleusSkiaGraphiteBridge
import Testing
@testable import NucleusRenderer

@MainActor @Test func gpuHeadless_readbackRowsOutliveTheSurfaceAndRenderer() async throws {
    let pixels = try unsafe withRequiredVulkanGraphite(
        presentation: .headless, applicationName: "Retained SHM readback"
    ) { _, context, recorder in
        let surface = unsafe recorder.makeOffscreenSurface(3, 2, .standard)
        var red = nucleus.skia.Color()
        red.r = 1
        unsafe surface.getCanvas().clear(red)
        let submitted = unsafe submitGraphiteAndWait(
            context: context, recording: recorder.snapRecording(), serial: 1)
        try requireTrue(submitted, "draw")
        let readback = unsafe context.beginSurfaceReadbackBGRA(surface)
        try requireTrue(unsafe readback.isValid(), "readback")
        let deadline = ContinuousClock.now + .seconds(5)
        while unsafe !readback.isComplete() && ContinuousClock.now < deadline {
            _ = unsafe context.pollCompletedSubmissionSerial()
        }
        try requireTrue(unsafe readback.isComplete(), "completion")
        return unsafe FrameCopyPixels(readback: readback, width: 3, height: 2)
    }
    let valid = await Task.detached {
        pixels.withRows { rows in
            let stride = pixels.rowBytes
            guard stride >= 12, rows.count == stride + 12 else { return false }
            return [0, 4, 8, stride, stride + 4, stride + 8].allSatisfy {
                rows[$0] == 0 && rows[$0 + 1] == 0 && rows[$0 + 2] == 255 && rows[$0 + 3] == 255
            }
        }
    }.value
    #expect(valid)
}
