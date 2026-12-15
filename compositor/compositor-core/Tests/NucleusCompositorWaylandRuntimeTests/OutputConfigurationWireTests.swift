import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusCompositorWindowScene
import NucleusLayers
import Testing
import WaylandTestSupport

@testable import NucleusCompositorWaylandRuntime

@MainActor
private final class DeferredConfiguration: OutputManagementDelegate {
    var received: [OutputConfigurationRequest] = []
    var live: (@MainActor () -> Bool)?
    var reply: (@MainActor (OutputConfigurationResult) -> Void)?

    func configureOutputs(
        _ requests: [OutputConfigurationRequest], testing: Bool,
        isLive: @escaping @MainActor () -> Bool,
        finish: @escaping @MainActor (OutputConfigurationResult) -> Void
    ) {
        received = requests
        live = isLive
        reply = finish
    }
}

extension WaylandProtocolConformanceTests {
    @Test(arguments: [OutputConfigurationResult.succeeded, .failed, .cancelled])
    func outputApplicationWaitsForItsOwnerAndRepliesOnce(result: OutputConfigurationResult) throws {
        let sink = InMemoryCommitSink()
        let runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        let delegate = DeferredConfiguration()
        runtime.outputManagement.delegate = delegate
        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        runtime.outputManagement.publish([
            OutputState(id: 11, name: "A", mode: mode),
            OutputState(id: 22, name: "B", mode: mode, logicalX: 640),
        ])
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        var setup = WireBuilder()
        try bind(&setup, "zwlr_output_manager_v1", 3, client.globals())
        #expect(client.send(setup))
        client.pump()
        let events = client.drainEvents()
        let heads = events.filter { $0.objectId == 3 && $0.opcode == 0 }.map { $0.u32(0) }
        try #require(heads.count == 2)
        let serial = try #require(WireMessage.first(events, object: 3, opcode: 1)).u32(0)
        var request = WireBuilder()
        request.message(object: 3, opcode: 0) {
            $0.newId(4)
            $0.uint(serial)
        }
        request.message(object: 4, opcode: 0) {
            $0.newId(5)
            $0.object(heads[0])
        }
        request.message(object: 4, opcode: 1) { $0.object(heads[1]) }
        request.message(object: 4, opcode: 2) { _ in }
        #expect(client.send(request))
        client.pump()
        #expect(client.drainEvents().allSatisfy { $0.objectId != 4 })
        #expect(delegate.received.count == 2)
        #expect(delegate.live?() == true)
        delegate.reply?(result)
        delegate.reply?(.failed)
        #expect(delegate.live?() == false)
        // A single nonblocking flush may exhaust its scheduler turn. A
        // display sync follows both callbacks on the same event stream.
        var sync = WireBuilder()
        sync.message(object: 1, opcode: 0) { $0.newId(6) }
        try #require(client.send(sync))
        client.pump()
        let delivered = client.drainEvents()
        try #require(WireMessage.first(delivered, object: 6, opcode: 0) != nil)
        let replies = delivered.filter { $0.objectId == 4 }
        let opcode: UInt16 = result == .succeeded ? 0 : result == .failed ? 1 : 2
        #expect(replies.count == 1)
        #expect(replies.first?.opcode == opcode)
    }
}
