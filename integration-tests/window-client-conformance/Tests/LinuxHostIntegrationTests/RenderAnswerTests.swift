#if os(Linux)
import Glibc
import CompositorRenderRuntime
import CompositorServer
import RenderServerTestSupport
import Testing

/// The desktop hears what the renderer answers in its own turn, in the order
/// the renderer knew, and nothing of what it cancelled.
@MainActor
@Suite(.serialized)
struct RenderAnswerTests {
    private static let outputID: UInt64 = 7

    @Test func gpuDRM_refusalsWaitForTheTurnAndCancelledRequestsGetNone() throws {
        let fixture = try makeFixture()
        let server = fixture.desktop.server
        let turns = try #require(fixture.desktop.backend.renderService)
        let service = try #require(server.renderService)
        turns.takeTurn()
        #expect(turns.nextTurnDelay == nil)

        var answers: [String] = []
        // Without planes nothing can be imported, and no output has this ID.
        let unusable = RenderDmabuf(
            width: 8, height: 8, drmFormat: 0x3432_5258, modifier: 0, planes: [], traceID: 1)
        let unattached = RenderFrameCopy(
            outputID: 99, width: 8, height: 8, destination: .pixels)
        let copies = (0..<3).map { _ in server.makeRenderRequestID() }
        for (index, id) in copies.enumerated() {
            service.requestFrameCopy(id, unattached) { event in
                guard case .failed = event else { return }
                answers.append("copy \(index)")
                service.cancelFrameCopy(copies[2])
                // Asked during a turn, so answered in the next one.
                service.probeDmabuf(unusable) { _ in answers.append("probe in a turn") }
            }
        }
        let reads = (0..<2).map { _ in server.makeRenderRequestID() }
        for (index, id) in reads.enumerated() {
            service.beginReadSurface(id, clientSurfaceID: 42) {
                answers.append("read \(index): \($0 == nil ? "nothing" : "pixels")")
            }
        }
        service.probeDmabuf(unusable) { answers.append("probe: \($0)") }
        service.importDmabuf(
            RenderDmabufImport(
                clientSurfaceID: 42, buffer: unusable, content: 1, acquireFence: nil, traceUse: 1),
            refused: { answers.append("refused") }, retired: { answers.append("retired") })
        let snapshot = SurfaceSnapshot(in: server.snapshots)
        service.captureSurfaceSnapshot(snapshot.handle, of: 42) { answers.append("no snapshot") }
        service.cancelFrameCopy(copies[0])
        service.cancelReadSurface(reads[1])
        #expect(answers.isEmpty)
        #expect(turns.nextTurnDelay == 0)

        turns.takeTurn()
        #expect(
            answers == [
                "copy 1", "read 0: nothing", "probe: false", "retired", "refused", "no snapshot",
            ])
        #expect(turns.nextTurnDelay == 0)
        answers = []
        turns.takeTurn()
        #expect(answers == ["probe in a turn"])
        #expect(turns.nextTurnDelay == nil)
    }

    /// A copy learns of the frame that took it ahead of that frame's reply,
    /// which is how the desktop tells the copies of two frames apart. Its
    /// pixels follow once the GPU has them.
    @Test func gpuDRM_aCopyHearsOfItsFrameBeforeTheReply() throws {
        let fixture = try makeFixture()
        let desktop = fixture.desktop
        let turns = try #require(desktop.backend.renderService)
        let display = try #require(desktop.server.layout.display(id: Self.outputID))
        for _ in 0..<3 { fixture.presentFrame() }

        var reports: [String] = []
        desktop.onFrameReply = { _ in reports.append("reply") }
        desktop.server.renderService?.requestFrameCopy(
            desktop.server.makeRenderRequestID(),
            RenderFrameCopy(
                outputID: Self.outputID, width: 64, height: 36, destination: .pixels)
        ) { event in
            switch event {
            case .presented, .unchanged: reports.append("shown")
            case .copied(let pixels): reports.append("\(pixels?.width ?? 0) wide")
            case .failed: reports.append("failed")
            }
        }
        display.requestRedraw(.screencopy)
        #expect(reports.isEmpty)
        fixture.presentFrame()
        let deadline = ContinuousClock.now + .seconds(10)
        while reports.count < 3, ContinuousClock.now < deadline {
            turns.takeTurn()
            usleep(1_000)
        }
        #expect(reports == ["shown", "reply", "64 wide"])
        desktop.onFrameReply = nil
    }

    private func makeFixture() throws -> WaylandRouterTestFixture {
        guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        return try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 1920, pixelHeight: 1080)
                ]))
    }
}
#endif
