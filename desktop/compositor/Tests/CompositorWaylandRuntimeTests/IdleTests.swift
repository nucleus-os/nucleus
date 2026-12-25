import CompositorServerTypes
import Testing
import WaylandTestSupport

@testable import CompositorWaylandRuntime

/// When clients hear that the user is gone, and what keeps that from them.
@MainActor
@Suite(.serialized) struct IdleTests {
    /// A client that asks to hear after a second without input, once
    /// regularly and once whatever is inhibited.
    @MainActor
    private struct Watcher {
        let scene: FrameCallbackScene
        let manager: UInt32
        let regular: UInt32
        let inputOnly: UInt32

        init(_ scene: FrameCallbackScene) throws {
            self.scene = scene
            var request = WireBuilder()
            let seat = scene.allocateObject()
            try scene.bind(&request, "wl_seat", seat)
            manager = scene.allocateObject()
            try scene.bind(&request, "zwp_idle_inhibit_manager_v1", manager)
            let notifier = scene.allocateObject()
            try scene.bind(&request, "ext_idle_notifier_v1", notifier)
            regular = scene.allocateObject()
            inputOnly = scene.allocateObject()
            for (opcode, notification) in [(UInt16(1), regular), (2, inputOnly)] {
                request.message(object: notifier, opcode: opcode) {
                    $0.newId(notification)
                    $0.uint(1000)
                    $0.object(seat)
                }
            }
            scene.client.send(request)
            scene.client.pump()
            _ = scene.client.drainEvents()
        }

        func inhibit(for surface: UInt32) -> UInt32 {
            let inhibitor = scene.allocateObject()
            var request = WireBuilder()
            request.message(object: manager, opcode: 1) {
                $0.newId(inhibitor)
                $0.object(surface)
            }
            scene.client.send(request)
            scene.client.pump()
            return inhibitor
        }

        func destroy(_ object: UInt32) {
            var request = WireBuilder()
            request.message(object: object, opcode: 0) { _ in }
            scene.client.send(request)
            scene.client.pump()
        }

        /// Who hears of idleness after a second without input, before input
        /// ends it again.
        func hearing() -> Set<UInt32> {
            let idle = scene.runtime.idle
            // The loop's turn that finds what is inhibited now.
            idle.idleTick(nowMs: 1000)
            idle.noteUserInput(atMs: 1000)
            idle.idleTick(nowMs: 2000)
            scene.runtime.router.flushClients()
            scene.client.pump()
            let heard = scene.client.drainEvents().filter {
                ($0.objectId == regular || $0.objectId == inputOnly) && $0.opcode == 0
            }
            idle.noteUserInput(atMs: 2000)
            return Set(heard.map(\.objectId))
        }
    }

    @Test func anInhibitorHoldsBackOnlyRegularNotifications() throws {
        let scene = try FrameCallbackScene()
        let watcher = try Watcher(scene)
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        #expect(watcher.hearing() == [watcher.regular, watcher.inputOnly])
        let inhibitor = watcher.inhibit(for: wire)
        #expect(watcher.hearing() == [watcher.inputOnly])
        #expect(scene.runtime.idle.nextDeadlineMs == 3000)
        watcher.destroy(inhibitor)
        #expect(watcher.hearing() == [watcher.regular, watcher.inputOnly])
    }

    /// An application without a Wayland surface asks over the session bus.
    @Test func aRequestHoldsBackOnlyRegularNotifications() throws {
        let scene = try FrameCallbackScene()
        let watcher = try Watcher(scene)
        scene.runtime.idle.isHeldByRequest = true
        #expect(watcher.hearing() == [watcher.inputOnly])
        scene.runtime.idle.isHeldByRequest = false
        #expect(watcher.hearing() == [watcher.regular, watcher.inputOnly])
    }

    /// The end of a film starts the wait anew, however long nobody touched
    /// anything.
    @Test func theWaitStartsWhenAnInhibitorEnds() throws {
        let scene = try FrameCallbackScene()
        let watcher = try Watcher(scene)
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let idle = scene.runtime.idle
        idle.noteUserInput(atMs: 1000)
        let inhibitor = watcher.inhibit(for: wire)
        idle.idleTick(nowMs: 1100)
        idle.idleTick(nowMs: 90_000)
        watcher.destroy(inhibitor)
        idle.idleTick(nowMs: 100_000)
        #expect(idle.nextDeadlineMs == 101_000)
        idle.idleTick(nowMs: 100_999)
        scene.runtime.router.flushClients()
        scene.client.pump()
        let heard = scene.client.drainEvents().filter { $0.opcode == 0 }.map(\.objectId)
        #expect(heard.contains(watcher.inputOnly) && !heard.contains(watcher.regular))
        idle.idleTick(nowMs: 101_000)
        scene.runtime.router.flushClients()
        scene.client.pump()
        #expect(scene.client.drainEvents().contains { $0.objectId == watcher.regular })
    }

    /// A video keeps the display awake while its window shows, and not from
    /// behind.
    @Test func anInhibitorCountsWhileItsWindowShows() throws {
        let scene = try FrameCallbackScene()
        let watcher = try Watcher(scene)
        let everyone: Set = [watcher.regular, watcher.inputOnly]
        let (wire, surface) = try scene.makeSurface()
        _ = watcher.inhibit(for: wire)
        #expect(watcher.hearing() == everyone)

        let window = scene.mapWindow(surface)
        #expect(watcher.hearing() == [watcher.inputOnly])
        window.minimized = true
        #expect(watcher.hearing() == everyone)
        window.minimized = false
        window.spaceHidden = true
        #expect(watcher.hearing() == everyone)
        window.spaceHidden = false
        #expect(watcher.hearing() == [watcher.inputOnly])
        window.mapped = false
        #expect(watcher.hearing() == everyone)
    }
}
