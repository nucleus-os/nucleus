internal import NucleusRendering
import CompositorServer
import RenderModel
import Renderer
import Testing

@testable import CompositorRenderRuntime

private struct LifecycleTestWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

@MainActor
@Test func failedRendererBringupClosesTheAdoptedNodeAndInstallsNothing() {
    let server = NucleusCompositorServer()
    let runtime = DRMOutputBackend(server: server)
    #expect(server.renderService == nil)
    @MainActor final class Closed { var descriptors: [Int32] = [] }
    let closed = Closed()

    #expect(throws: OutputBackendBringUpFailure.noRenderer(renderNode: "/nonexistent/renderD999")) {
        try runtime.bringUp(
            renderNode: "/nonexistent/renderD999",
            displayNode: "/nonexistent/card999",
            displayFd: -1,
            closeDisplay: { descriptor in
                MainActor.assumeIsolated { closed.descriptors.append(descriptor) }
            },
            enableValidation: false,
            resourceHost: SwiftResourceHost(),
            asyncRenderWakeSink: LifecycleTestWakeSink())
    }
    #expect(server.renderService == nil)
    #expect(server.renderDevice == nil)
    #expect(server.clientSynchronization == nil)
    #expect(closed.descriptors == [-1], "the adopted node closes with the failed bring-up")
}
