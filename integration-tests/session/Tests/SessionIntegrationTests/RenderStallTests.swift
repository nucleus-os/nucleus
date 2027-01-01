import Foundation
import Glibc
import SessionTestSupport
import Testing
import WaylandTestSupport

extension SessionTests {
    /// The compositor gives up a render device that stops without reporting
    /// a loss: a driver call that never returns, or work never reported
    /// finished. No wait ends that work and nothing it uses can be reused,
    /// so the compositor does not replace the device in place. It ends
    /// without the device, and the session relaunches it. The device-loss
    /// layer stops the device, and nothing reaches the GPU that it could hang
    /// on.
    @MainActor
    @Suite(.kmsTier)
    struct RenderStallTests {
        static let firstColor: UInt32 = 0xff_30_70_30
        static let nextColor: UInt32 = 0xff_30_80_30

        /// The window's next image makes the compositor submit the frame the
        /// device stops at. The compositor ends, the session starts a new
        /// one, and a client of the new one shows its window. A submission
        /// that never returns holds the renderer's thread past its limit; work
        /// never reported finished stalls the renderer, which still runs.
        @Test(arguments: [RenderDeviceStall.submission, .completion])
        func aStoppedRenderDeviceEndsTheCompositorAndTheSessionRelaunchesIt(
            _ stall: RenderDeviceStall
        ) async throws {
            try await TestSession.run(deviceLoss: true) { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                let window = try DeliveryClient(
                    session, width: 240, height: 160, verifyPixels: false, fill: Self.firstColor)
                let compositor = try #require(session.processID(of: "BitmeadowCompositor"))
                try await session.awaitQuiet(output)
                try session.stallRenderDevice(stall)
                // A device that only hides its completions still shows the
                // image; one stopped in its submission never does.
                _ = try? window.present(fill: Self.nextColor)

                let deadline = ContinuousClock.now.advanced(by: .seconds(45))
                var relaunched: pid_t?
                while relaunched == nil, ContinuousClock.now < deadline {
                    if let current = session.processID(of: "BitmeadowCompositor"),
                        current != compositor
                    {
                        relaunched = current
                    } else {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                }
                try #require(
                    relaunched != nil,
                    "the compositor did not end and come back:\n\(session.log)")
                #expect(kill(compositor, 0) == -1 && errno == ESRCH, "the stopped compositor runs")
                // A renderer stuck in its driver is given up by its thread; a
                // renderer that still runs gives up its device's work.
                let reason =
                    switch stall {
                    case .submission: "renderer: its thread spent"
                    case .completion: "renderer: its GPU finished no work and reported no loss"
                    }
                let log = session.log
                #expect(
                    log.contains(reason) && log.contains("ending the compositor without it"),
                    "the compositor did not give the stopped device up:\n\(log)")
                #expect(
                    !log.contains("render device replaced"),
                    "the compositor replaced a device that only stopped:\n\(log)")

                // The new compositor presents, and its client's window shows.
                let presenting = ContinuousClock.now.advanced(by: .seconds(30))
                var presented = false
                while !presented, ContinuousClock.now < presenting {
                    if let frames = try? session.frames(), !frames.isEmpty,
                        frames.allSatisfy({ $0.presentedFrames > 0 })
                    {
                        presented = true
                    } else {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                }
                try #require(presented, "the relaunched compositor presents nothing")
                let nextOutput = try #require(try session.outputs().first(where: \.enabled)?.id)
                let client = try DeliveryClient(
                    session, width: 240, height: 160, verifyPixels: false, fill: Self.firstColor)
                try await session.awaitQuiet(nextOutput)
                let shown = try session.capture(nextOutput)
                withExtendedLifetime(client) {}
                #expect(
                    DeviceLossTests.region(of: Self.firstColor, in: shown) != nil,
                    """
                    the relaunched compositor does not show its client's window: \
                    \(shown.keep(named: "render-stall-\(stall.rawValue)"))
                    """)
            }
        }
    }
}
