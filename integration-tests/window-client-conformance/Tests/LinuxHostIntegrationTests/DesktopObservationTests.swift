#if os(Linux)
import Glibc
import CompositorRenderRuntime
import ControlProtocol
import RenderServerTestSupport
import BitmeadowWindowClientContracts
import BitmeadowWindowClientWayland
import Testing

/// What the control socket's `windows`, `frames`, and `watch` read, from a
/// desktop a real client maps a window on.
@MainActor
@Suite(.serialized)
struct DesktopObservationTests {
    @Test func aMappedWindowIsListedAndItsEventNamesThePresentationShowingIt() throws {
        let fixture = try #require(
            WaylandRouterTestFixture(outputs: [
                VirtualOutputBackend.Output(id: 1, name: "DP-1", pixelWidth: 1280, pixelHeight: 720)
            ]))
        while fixture.presentFrame() {}
        let observation = fixture.desktop.observation
        observation.subscription = ControlWatch(framesPerSecond: 1)
        // A new watcher learns of the output, and of the path its settled
        // frames are displayed by.
        let initial = observation.takeEvents()
        #expect(initial.map(\.kind) == [.outputAdded, .outputPathChanged])
        #expect(initial.last?.output?.rawValue == 1)

        let client = try ShmClient(fixture: fixture, title: "observed")
        var configured = false
        client.window.onEvent = { event in
            if case .configured = event { configured = true }
        }
        client.pump(fixture, until: { configured })
        try client.present(
            width: 320, height: 200, logicalWidth: 320, logicalHeight: 200,
            color: [0x30, 0x90, 0xE0, 0xFF])
        client.pump(fixture)

        let window = try #require(
            observation.controlWindows.first { $0.appId == "cloud.bitmeadow.observed" })
        #expect(window.processId == getpid())
        #expect(window.output?.rawValue == 1)
        #expect(window.frame.width > 0 && window.frame.height > 0)
        // A change waits for the frame that shows it, which the window's
        // mapping has asked for, as the session's loop collects each turn.
        fixture.desktop.server.drainChanges()
        fixture.desktop.armFrames()
        #expect(!observation.takeEvents().contains { $0.kind == .windowMapped })

        try #require(fixture.presentFrame())
        let events = observation.takeEvents()
        let mapped = try #require(events.first { $0.kind == .windowMapped })
        let frames = try #require(observation.controlFrames.first)
        #expect(mapped.window?.id == window.id)
        #expect(mapped.presentation == frames.latest)
        #expect(events.contains { $0.kind == .framePresented && $0.presentation == frames.latest })
        #expect(frames.presentedFrames >= 2)
        #expect(frames.refreshNanoseconds > 0)

        client.close(fixture: fixture)
        fixture.desktop.server.drainChanges()
        while fixture.presentFrame() {}
        let closed = observation.takeEvents().filter { $0.kind == .windowClosed }
        #expect(closed.map(\.window?.id) == [window.id])
        #expect(!observation.controlWindows.contains { $0.id == window.id })
    }

    @Test func nothingQueuesWhileNobodyWatches() throws {
        let fixture = try #require(
            WaylandRouterTestFixture(outputs: [
                VirtualOutputBackend.Output(id: 1, name: "DP-1", pixelWidth: 640, pixelHeight: 480)
            ]))
        while fixture.presentFrame() {}
        let client = try ShmClient(fixture: fixture, title: "unwatched")
        var configured = false
        client.window.onEvent = { event in
            if case .configured = event { configured = true }
        }
        client.pump(fixture, until: { configured })
        try client.present(
            width: 64, height: 64, logicalWidth: 64, logicalHeight: 64,
            color: [0, 0, 0xFF, 0xFF])
        client.pump(fixture)
        fixture.desktop.server.drainChanges()
        while fixture.presentFrame() {}
        let observation = fixture.desktop.observation
        #expect(observation.controlWindows.count == 1)
        observation.subscription = ControlWatch()
        #expect(!observation.takeEvents().contains { $0.kind == .windowMapped })
        client.close(fixture: fixture)
    }
}
#endif
