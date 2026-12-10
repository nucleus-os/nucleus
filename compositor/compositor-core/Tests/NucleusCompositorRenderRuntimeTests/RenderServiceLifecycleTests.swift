internal import NucleusAppHostProtocols
import NucleusCompositorServer
import NucleusRenderModel
import NucleusRenderer
import Testing

@testable import NucleusCompositorRenderRuntime

private struct LifecycleTestWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

@MainActor
@Test func failedRendererBringupClosesTheAdoptedNodeAndInstallsNothing() {
    let server = NucleusCompositorServer()
    let runtime = DRMOutputBackend(server: server)
    let resourceHost = SwiftResourceHost()
    let store = RetainedTreeStore(resourceHost: resourceHost)
    #expect(server.renderService == nil)
    final class Closed { var descriptors: [Int32] = [] }
    let closed = Closed()

    #expect(throws: OutputBackendBringUpFailure.noRenderer(renderNode: "/nonexistent/renderD999")) {
        try runtime.bringUp(
            renderNode: "/nonexistent/renderD999",
            displayNode: "/nonexistent/card999",
            displayFd: -1,
            closeDisplay: { closed.descriptors.append($0) },
            dmabufMainDevice: 0,
            enableValidation: false,
            store: store,
            resourceHost: resourceHost,
            asyncRenderWakeSink: LifecycleTestWakeSink())
    }
    #expect(server.renderService == nil)
    #expect(closed.descriptors == [-1], "the adopted node closes with the failed bring-up")
}
