internal import BitmeadowRendering
import CompositorServer
import RenderModel
import Renderer
import Testing

@testable import CompositorRenderRuntime
@testable import CompositorRendererLinux

private struct LifecycleTestWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

@MainActor
@Test func failedRendererBringupClosesTheAdoptedNodeAndInstallsNothing() async {
    let server = BitmeadowCompositorServer()
    let runtime = DRMOutputBackend(server: server, wake: {})
    #expect(server.renderService == nil)
    @MainActor final class Closed { var descriptors: [Int32] = [] }
    let closed = Closed()

    await #expect(throws: DisplayBringUpFailure.noRenderer(renderNode: "/nonexistent/renderD999")) {
        try await runtime.bringUp(
            gpus: [
                DisplayGPU(
                    renderPath: "/nonexistent/renderD999",
                    displays: [DisplayNode(path: "/nonexistent/card999", fileDescriptor: -1)])
            ],
            seat: SeatDisplays(name: "seat0"),
            closeDisplay: { descriptor in
                MainActor.assumeIsolated { closed.descriptors.append(descriptor) }
            },
            enableValidation: false,
            resourceHost: SwiftResourceHost(),
            asyncRenderWakeSink: LifecycleTestWakeSink())
    }
    #expect(server.renderService == nil)
    #expect(server.renderDevices.isEmpty)
    #expect(server.clientSynchronization == nil)
    #expect(closed.descriptors == [-1], "the adopted node closes with the failed bring-up")
    await runtime.end()
    #expect(closed.descriptors == [-1], "a backend that never came up has nothing to end")
}
