#if canImport(Metal)
import GPUCore
@testable import GPUMetal
import Metal
import Testing

/// What the device does once the GPU has stopped one of its frames. Metal's
/// queue signals nothing afterward. A test cannot stop the GPU without
/// disturbing the machine, so these record the failure themselves.
@Suite(.serialized) struct FailureTests {
    @Test func aStoppedFrameBlocksNoLaterWait() throws {
        var device = try makeDevice()
        try device.checkHealth()
        // A frame the queue never finishes.
        device.signaled = 1
        device.feedback.recordFailure("recorded by the test")
        device.waitIdle()

        var failure: GPUError?
        do { try device.checkHealth() } catch { failure = error }
        guard case .deviceUnavailable = failure else {
            Issue.record("a failed device reported \(String(describing: failure))")
            return
        }
    }

    /// The window waits for this value on its own queue.
    @Test func aFailedDeviceStillReleasesItsWindow() throws {
        let device = try makeDevice()
        let event = try #require(device.device.makeSharedEvent())
        device.feedback.recordFailure("recorded by the test")
        device.signalPresentationReady(event, value: 7)
        #expect(event.signaledValue == 7)
    }

    @Test func aFrameThatOnlyRendersReportsItsTime() async throws {
        var device = try makeDevice()
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: 512, height: 512, format: .rgba16Float, usage: .renderTarget))
        let pass = RenderPassDescriptor(
            width: 512, height: 512, colors: [ColorAttachment(target.handle, load: .clear(.one))])
        device.frame { frame in frame.render("clear", pass) { _ in } }
        device.waitIdle()
        // The feedback handler runs on Metal's completion thread, shortly after completion.
        var waited = 0
        while device.lastFrameStats.gpuMilliseconds == 0 && waited < 100 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(device.lastFrameStats.gpuMilliseconds > 0)
    }
}
#endif
