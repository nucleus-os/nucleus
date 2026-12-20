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

    /// The reply to a frame names the copies the frame took. Their pixels
    /// follow once the GPU has them, and each copy arrives once.
    @Test func gpuDRM_aFramesReplyNamesTheCopiesItTook() throws {
        let fixture = try makeFixture()
        let desktop = fixture.desktop
        let turns = try #require(desktop.backend.renderService)
        for _ in 0..<3 { fixture.presentFrame() }

        var reports: [String] = []
        let copy = desktop.wayland.copyFrame(
            RenderFrameCopy(
                outputID: Self.outputID, width: 64, height: 36, destination: .pixels),
            taken: { reports.append("taken") }
        ) { reports.append("\($0?.pixels?.width ?? 0) wide") }
        try #require(copy != nil)
        #expect(reports.isEmpty)
        fixture.presentFrame()
        #expect(reports.first == "taken")
        let deadline = ContinuousClock.now + .seconds(10)
        while reports.count < 2, ContinuousClock.now < deadline {
            turns.takeTurn()
            usleep(1_000)
        }
        #expect(reports == ["taken", "64 wide"])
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
