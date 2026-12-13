#if os(Linux)
import Glibc
import NucleusCompositorRenderRuntime
import NucleusRenderServerTestSupport
import NucleusWindowClientContracts
import NucleusWindowClientWayland
import Testing

/// Releasing the desktop is its only teardown: with a client connected and a
/// frame of its buffer still on the GPU, the release frees the composition,
/// the renderer, and the output backend.
@MainActor
@Suite(.serialized)
struct DesktopReleaseTests {
    // Its own process: NVIDIA lists its GPU for only about eleven Vulkan
    // instances in a process without an X display, and this suite's process
    // already makes that many.
    @Test func gpuDRM_releasingTheDesktopMidFrameReleasesItsGraph() async throws {
        guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        await #expect(processExitsWith: .success) { [node = node as String] in
            try await MainActor.run { try Self.releaseMidFrame(renderNode: node) }
        }
    }

    private static func releaseMidFrame(renderNode node: String) throws {
        weak var releasedServer: AnyObject?
        weak var releasedBackend: VirtualOutputBackend?
        var client: ShmClient?
        do {
            let fixture = try #require(
                WaylandRouterTestFixture(
                    renderNode: node,
                    outputs: [
                        VirtualOutputBackend.Output(
                            id: 1, name: "DP-1", pixelWidth: 1280, pixelHeight: 720)
                    ]))
            releasedServer = fixture.desktop.server
            releasedBackend = fixture.backend
            let window = try ShmClient(fixture: fixture)
            client = window
            var configured = false
            window.window.onEvent = { event in
                if case .configured = event { configured = true }
            }
            window.pump(fixture, until: { configured })
            try window.present(
                width: 320, height: 200, logicalWidth: 320, logicalHeight: 200,
                color: [0x30, 0x90, 0xE0, 0xFF])
            window.pump(fixture)

            // Compose the client's frame and leave its flip pending.
            fixture.desktop.armFrames()
            let deadline = try #require(fixture.desktop.nextTickNs())
            fixture.backend.advance(toNanoseconds: deadline)
            let attempts = fixture.desktop.renderDueOutputs()
            try #require(attempts.values.contains { $0.outcome == .submitted })
            try #require(fixture.backend.nextFlipNs() != nil, "the frame is still in flight")
        }

        // The client outlives the desktop it was connected to.
        try withExtendedLifetime(client) {
            try #require(releasedServer == nil)
            try #require(releasedBackend == nil)
        }
    }
}
#endif
