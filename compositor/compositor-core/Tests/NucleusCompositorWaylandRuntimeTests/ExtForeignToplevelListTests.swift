import NucleusCompositorServer
import NucleusCompositorServerTypes
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch
import WaylandTestSupport

@testable import NucleusCompositorWaylandRuntime

/// ext_foreign_toplevel_list_v1 at the wire: every client lists the same
/// application windows under the same identifiers, follows their titles, and
/// hears when they close.
@MainActor
@Suite struct ExtForeignToplevelListTests {
    /// Event opcodes: the list's `toplevel` and `finished`; a handle's
    /// `closed`, `done`, `title`, `app_id`, and `identifier`.
    private enum Event {
        static let toplevel: UInt16 = 0
        static let finished: UInt16 = 1
        static let closed: UInt16 = 0
        static let done: UInt16 = 1
        static let title: UInt16 = 2
        static let identifier: UInt16 = 4
    }

    @MainActor
    private struct Fixture {
        let graph: WaylandTestGraph
        let router: NucleusWaylandRouter
        let list: ExtForeignToplevelList

        init() throws {
            graph = WaylandTestGraph()
            router = try #require(NucleusWaylandRouter())
            graph.compositor().register(in: router)
            list = ExtForeignToplevelList(server: graph.server)
            list.register(in: router)
        }

        func window(title: String) -> Window {
            let window = graph.server.createWindow(source: .xdg)
            window.managedAppWindow = true
            window.title = title
            window.appId = "app"
            window.mapped = true
            graph.server.drainChanges()
            return window
        }

        /// A client bound to the list as object 3, and the events it heard.
        func bind() throws -> (WaylandTestClient, [WireMessage]) {
            let client = try #require(WaylandTestClient(display: router.display))
            let global = try #require(
                client.globals().first { $0.interface == "ext_foreign_toplevel_list_v1" })
            var request = WireBuilder()
            request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                $0.uint(global.name)
                $0.string(global.interface)
                $0.uint(global.version)
                $0.newId(3)
            }
            client.send(request)
            client.pump()
            return (client, client.drainEvents())
        }
    }

    /// Each listed handle's identifier, by its title.
    private func identifiers(_ events: [WireMessage]) -> [String: String] {
        var titles: [UInt32: String] = [:]
        var identifiers: [UInt32: String] = [:]
        for event in events {
            if event.opcode == Event.title { titles[event.objectId] = event.string(0) }
            if event.opcode == Event.identifier { identifiers[event.objectId] = event.string(0) }
        }
        return Dictionary(
            uniqueKeysWithValues: identifiers.compactMap { handle, identifier in
                titles[handle].map { ($0, identifier) }
            })
    }

    @Test func everyClientListsTheSameWindowsUnderTheSameIdentifiers() throws {
        let fixture = try Fixture()
        _ = fixture.window(title: "one")
        _ = fixture.window(title: "two")
        let (_, first) = try fixture.bind()
        let (_, second) = try fixture.bind()
        #expect(first.filter { $0.objectId == 3 && $0.opcode == Event.toplevel }.count == 2)
        let listed = identifiers(first)
        #expect(Set(listed.keys) == ["one", "two"])
        #expect(listed["one"] != listed["two"])
        #expect(identifiers(second) == listed)
    }

    @Test func aHandleFollowsItsTitleAndClosesWithItsWindow() throws {
        let fixture = try Fixture()
        let window = fixture.window(title: "before")
        let (client, events) = try fixture.bind()
        let handle = try #require(
            WireMessage.first(events, object: 3, opcode: Event.toplevel)?.u32(0))
        #expect(events.contains { $0.objectId == handle && $0.opcode == Event.done })

        window.title = "after"
        fixture.graph.server.drainChanges()
        let retitled = client.drainEvents().filter { $0.objectId == handle }
        #expect(retitled.map(\.opcode) == [Event.title, Event.done])
        #expect(retitled.first?.string(0) == "after")

        _ = fixture.graph.server.destroyWindow(id: window.id)
        fixture.graph.server.drainChanges()
        let closed = client.drainEvents()
        #expect(closed.contains { $0.objectId == handle && $0.opcode == Event.closed })
    }

    @Test func stoppingEndsTheListWithFinished() throws {
        let fixture = try Fixture()
        _ = fixture.window(title: "one")
        let (client, _) = try fixture.bind()
        var stop = WireBuilder()
        stop.message(object: 3, opcode: 0) { _ in }
        client.send(stop)
        client.pump()
        #expect(client.drainEvents().contains { $0.objectId == 3 && $0.opcode == Event.finished })
        _ = fixture.window(title: "later")
        #expect(!client.drainEvents().contains { $0.objectId == 3 && $0.opcode == Event.toplevel })
    }
}
