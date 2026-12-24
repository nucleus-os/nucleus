import Glibc
import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Layers
import LinuxPrimitives
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandTestSupport

@testable import CompositorWaylandRuntime

extension WaylandProtocolConformanceTests {
    @Test func seatPublishesKeymapAndRoutesInputWithShortcutInhibition() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let seat = runtime.seat
        seat.updateCapabilities(pointer: true, keyboard: true, touch: false)
        seat.updateRepeatInfo(rate: 25, delay: 600)
        let fd = unsafe memfd_create("seat-keymap", 0)
        try #require(fd >= 0)
        let descriptor = LinuxOwnedFileDescriptor(adopting: fd)
        try #require(ftruncate(fd, 4096) == 0)
        seat.updateKeymap(descriptor: consume descriptor, size: 4096)
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_seat", 3, globals)
        try bind(&setup, "wl_compositor", 4, globals)
        try bind(&setup, "zwp_keyboard_shortcuts_inhibit_manager_v1", 5, globals)
        setup.message(object: 3, opcode: 0) { $0.newId(6) }
        setup.message(object: 3, opcode: 1) { $0.newId(7) }
        setup.message(object: 4, opcode: 0) { $0.newId(8) }
        func inhibit(_ builder: inout WireBuilder, id: UInt32) {
            builder.message(object: 5, opcode: 1) {
                $0.newId(id)
                $0.object(8)
                $0.object(3)
            }
        }
        inhibit(&setup, id: 9)
        try #require(client.send(setup))
        client.pump()
        let initial = try client.receiveEvents()
        let caps = try #require(WireMessage.first(initial.messages, object: 3, opcode: 0))
        let name = try #require(WireMessage.first(initial.messages, object: 3, opcode: 1))
        #expect(caps.u32(0) == 3)
        #expect(name.string(0) == "seat0")
        let keymap = try #require(WireMessage.first(initial.messages, object: 7, opcode: 0))
        #expect(keymap.u32(0) == 1)
        #expect(keymap.u32(4) == 4096)
        try #require(initial.rights.count == 1)
        let extent = initial.rights[0].withDescriptor { lseek($0, 0, SEEK_END) }
        #expect(extent == 4096)
        let info = try #require(WireMessage.first(initial.messages, object: 7, opcode: 5))
        #expect(info.i32(0) == 25)
        #expect(info.i32(4) == 600)
        let target = try #require(surface(in: runtime.compositor, withWireObjectID: 8))
        let key = try #require(target.protocolResource?.clientID)
        let enterSerial = seat.pointerEnter(target, surfaceX: 12, surfaceY: 34)
        let buttonSerial = seat.pointerButton(
            clientKey: key, surface: target, timeMsec: 100, button: 0x110, state: 1)
        seat.pointerAxis(clientKey: key, timeMsec: 100, axis: 0, delta: 1, value120: 120, source: 0)
        seat.pointerFrame(clientKey: key)
        seat.keyboardEnter(target)
        seat.keyboardKey(clientKey: key, timeMsec: 100, keycode: 64, keyState: 1)
        seat.keyboardModifiers(clientKey: key, depressed: 4, latched: 0, locked: 0, group: 0)
        seat.keyboardLeave(target)
        let events = client.drainEvents()
        let enter = try #require(WireMessage.first(events, object: 6, opcode: 0))
        #expect(enter.u32(0) == enterSerial)
        #expect(enter.u32(4) == 8)
        #expect(enter.i32(8) == 12 * 256)
        #expect(enter.i32(12) == 34 * 256)
        let button = try #require(WireMessage.first(events, object: 6, opcode: 3))
        #expect(button.u32(0) == buttonSerial)
        #expect(button.u32(8) == 0x110)
        #expect(button.u32(12) == 1)
        let axis = try #require(WireMessage.first(events, object: 6, opcode: 9))
        #expect(axis.i32(4) == 120)
        let scrolling = events.filter { $0.objectId == 6 && [6, 9, 4, 5].contains($0.opcode) }
        #expect(scrolling.map(\.opcode).suffix(4) == [6, 9, 4, 5])
        let focused = try #require(WireMessage.first(events, object: 7, opcode: 1))
        #expect(focused.u32(4) == 8)
        let press = try #require(WireMessage.first(events, object: 7, opcode: 3))
        #expect(press.u32(8) == 64)
        #expect(press.u32(12) == 1)
        #expect(events.contains { $0.objectId == 7 && $0.opcode == 4 && $0.u32(4) == 4 })
        #expect(events.filter { $0.objectId == 9 }.map(\.opcode) == [0, 1])
        // Each crossing is complete by itself: no later input frames it.
        seat.pointerLeave(target)
        #expect(client.drainEvents().filter { $0.objectId == 6 }.map(\.opcode) == [1, 5])
        _ = seat.pointerEnter(target, surfaceX: 1, surfaceY: 1)
        #expect(client.drainEvents().filter { $0.objectId == 6 }.map(\.opcode) == [0, 5])
        var duplicate = WireBuilder()
        inhibit(&duplicate, id: 10)
        try #require(client.send(duplicate))
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == 5)
        #expect(error.code == 0)
    }

    /// A pointer bound while the pointer is over its client's surface enters
    /// that surface where the pointer is now, and leaves the client's other
    /// pointers' cursor requests valid. So does one bound after the seat lost
    /// its pointer and has one again.
    @Test func aPointerBoundUnderThePointerEntersItsSurface() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let seat = runtime.seat
        seat.updateCapabilities(pointer: true, keyboard: true, touch: false)
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_seat", 3, globals)
        try bind(&setup, "wl_compositor", 4, globals)
        setup.message(object: 4, opcode: 0) { $0.newId(5) }
        try #require(client.send(setup))
        client.pump()
        _ = client.drainEvents()
        let target = try #require(surface(in: runtime.compositor, withWireObjectID: 5))
        let key = try #require(target.protocolResource?.clientID)

        func bindPointer(_ id: UInt32) throws -> [WireMessage] {
            var take = WireBuilder()
            take.message(object: 3, opcode: 0) { $0.newId(id) }
            try #require(client.send(take))
            client.pump()
            return client.drainEvents()
        }
        #expect(seat.pointerEnter(target, surfaceX: 1, surfaceY: 2) == 0)
        seat.pointerMotionRaw(
            target, clientKey: key, timeMsec: 1, surfaceX: 12, surfaceY: 34, dx: 11, dy: 32,
            dxUnaccel: 11, dyUnaccel: 32)
        let first = try bindPointer(6)
        #expect(first.filter { $0.objectId == 6 }.map(\.opcode) == [0, 5])
        let enter = try #require(WireMessage.first(first, object: 6, opcode: 0))
        let serial = enter.u32(0)
        #expect(enter.u32(4) == 5)
        #expect(enter.i32(8) == 12 * 256 && enter.i32(12) == 34 * 256)
        #expect(seat.acceptsCursorRequest(client: key, serial: serial))

        let second = try bindPointer(7)
        #expect(second.map(\.objectId) == [7, 7])
        #expect(WireMessage.first(second, object: 7, opcode: 0)?.u32(0) == serial)
        #expect(seat.acceptsCursorRequest(client: key, serial: serial))

        seat.updateCapabilities(pointer: false, keyboard: true, touch: false)
        #expect(!seat.acceptsCursorRequest(client: key, serial: serial))
        seat.updateCapabilities(pointer: true, keyboard: true, touch: false)
        _ = client.drainEvents()
        let again = try bindPointer(8)
        #expect(again.map(\.objectId) == [8, 8])
        let renewed = try #require(WireMessage.first(again, object: 8, opcode: 0)).u32(0)
        #expect(renewed != serial)
        #expect(seat.acceptsCursorRequest(client: key, serial: renewed))

        seat.pointerLeave(target)
        _ = client.drainEvents()
        #expect(try bindPointer(9).isEmpty)
    }

    @Test func pointerConstraintsFollowFocusAndMotionPreservesFixedPointDeltas() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        runtime.seat.updateCapabilities(pointer: true, keyboard: true, touch: false)
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var batch = WireBuilder()
        try bind(&batch, "wl_compositor", 3, globals)
        try bind(&batch, "wl_seat", 4, globals)
        try bind(&batch, "zwp_pointer_constraints_v1", 5, globals)
        try bind(&batch, "zwp_relative_pointer_manager_v1", 6, globals)
        batch.message(object: 4, opcode: 0) { $0.newId(7) }
        batch.message(object: 6, opcode: 1) {
            $0.newId(8)
            $0.object(7)
        }
        for id: UInt32 in [9, 10] {
            batch.message(object: 3, opcode: 0) { $0.newId(id) }
        }
        func constraint(_ builder: inout WireBuilder, id: UInt32, target: UInt32, opcode: UInt16) {
            builder.message(object: 5, opcode: opcode) {
                $0.newId(id)
                $0.object(target)
                $0.object(7)
                $0.object(0)
                $0.uint(2)
            }
        }
        constraint(&batch, id: 11, target: 9, opcode: 1)
        constraint(&batch, id: 12, target: 10, opcode: 2)
        try #require(client.send(batch))
        client.pump()
        let initial = client.drainEvents()
        #expect(!initial.contains { $0.objectId == 11 || $0.objectId == 12 })
        let locked = try #require(surface(in: runtime.compositor, withWireObjectID: 9))
        let confined = try #require(surface(in: runtime.compositor, withWireObjectID: 10))
        let constraints = runtime.pointerConstraints
        constraints.notifyPointerFocus(old: nil, new: locked)
        let key = try #require(locked.protocolResource?.clientID)
        let relative = try #require(runtime.seat.relativePointer)
        relative.emitRelativeMotion(
            clientKey: key, timestampUs: (UInt64(1) << 32) | 2,
            dx: 1, dy: 2, dxUnaccel: 3, dyUnaccel: 4)
        constraints.notifyPointerFocus(old: locked, new: nil)
        constraints.notifyPointerFocus(old: nil, new: confined)
        constraints.notifyPointerFocus(old: confined, new: nil)
        let events = client.drainEvents()
        let motion = try #require(WireMessage.first(events, object: 8, opcode: 0))
        #expect([0, 4, 8, 12, 16, 20].map { motion.i32($0) } == [1, 2, 256, 512, 768, 1024])
        for id: UInt32 in [11, 12] {
            #expect(events.filter { $0.objectId == id }.map(\.opcode) == [0, 1])
        }
        var duplicate = WireBuilder()
        constraint(&duplicate, id: 13, target: 9, opcode: 1)
        try #require(client.send(duplicate))
        client.pump()
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == 5)
        #expect(error.code == 1)
    }

    @Test func inhibitionSuppressesOnlyRegularIdleNotifications() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var batch = WireBuilder()
        try bind(&batch, "wl_compositor", 3, globals)
        try bind(&batch, "wl_seat", 4, globals)
        try bind(&batch, "zwp_idle_inhibit_manager_v1", 5, globals)
        try bind(&batch, "ext_idle_notifier_v1", 6, globals)
        batch.message(object: 3, opcode: 0) { $0.newId(7) }
        batch.message(object: 5, opcode: 1) {
            $0.newId(8)
            $0.object(7)
        }
        for opcode: UInt16 in [1, 2] {
            batch.message(object: 6, opcode: opcode) {
                $0.newId(8 + UInt32(opcode))
                $0.uint(1000)
                $0.object(4)
            }
        }
        try #require(client.send(batch))
        client.pump()
        let idle = runtime.idle
        #expect(idle.inhibitorCount == 1)
        idle.noteUserInput(atMs: 1000)
        idle.idleTick(nowMs: 2000)
        func notifications(_ opcode: UInt16) -> [UInt32] {
            client.drainEvents().filter {
                ($0.objectId == 9 || $0.objectId == 10) && $0.opcode == opcode
            }.map(\.objectId).sorted()
        }
        #expect(notifications(0) == [10])
        var release = WireBuilder()
        release.message(object: 8, opcode: 0) { _ in }
        try #require(client.send(release))
        client.pump()
        #expect(idle.inhibitorCount == 0)
        idle.idleTick(nowMs: 3000)
        #expect(notifications(0) == [9])
        idle.noteUserInput(atMs: 3500)
        #expect(notifications(1) == [9, 10])
    }

    /// What one client copied is offered to the client that takes keyboard
    /// focus next, whether or not that client holds a `wl_keyboard`.
    @Test func aClientGainingKeyboardFocusIsOfferedTheSelection() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        let seat = runtime.seat
        seat.updateCapabilities(pointer: true, keyboard: true, touch: false)

        // The copying client: a pointer for the press that authorizes the
        // copy, a surface, a source offering text, and a data device.
        let copier = try #require(WaylandTestClient(display: runtime.router.display))
        defer { copier.destroy() }
        var copierSetup = WireBuilder()
        let copierGlobals = copier.globals()
        try bind(&copierSetup, "wl_seat", 3, copierGlobals)
        try bind(&copierSetup, "wl_compositor", 4, copierGlobals)
        try bind(&copierSetup, "wl_data_device_manager", 5, copierGlobals)
        copierSetup.message(object: 3, opcode: 0) { $0.newId(6) }
        copierSetup.message(object: 4, opcode: 0) { $0.newId(7) }
        copierSetup.message(object: 5, opcode: 0) { $0.newId(8) }
        copierSetup.message(object: 5, opcode: 1) {
            $0.newId(9)
            $0.object(3)
        }
        copierSetup.message(object: 8, opcode: 0) { $0.string("text/plain") }
        try #require(copier.send(copierSetup))
        copier.pump()
        let copied = try #require(surface(in: runtime.compositor, withWireObjectID: 7))
        let copierKey = try #require(copied.protocolResource?.clientID)
        _ = seat.pointerEnter(copied, surfaceX: 1, surfaceY: 1)
        let press = seat.pointerButton(
            clientKey: copierKey, surface: copied, timeMsec: 100, button: 0x110, state: 1)
        var copy = WireBuilder()
        copy.message(object: 9, opcode: 1) {
            $0.object(8)
            $0.uint(press)
        }
        try #require(copier.send(copy))
        copier.pump()

        // The pasting client holds only a surface and a data device.
        let paster = try #require(WaylandTestClient(display: runtime.router.display))
        defer { paster.destroy() }
        var pasterSetup = WireBuilder()
        let pasterGlobals = paster.globals()
        try bind(&pasterSetup, "wl_seat", 3, pasterGlobals)
        try bind(&pasterSetup, "wl_compositor", 4, pasterGlobals)
        try bind(&pasterSetup, "wl_data_device_manager", 5, pasterGlobals)
        // Its surface is the only one with wire id 6: the copier's 6 is a
        // pointer.
        pasterSetup.message(object: 4, opcode: 0) { $0.newId(6) }
        pasterSetup.message(object: 5, opcode: 1) {
            $0.newId(7)
            $0.object(3)
        }
        try #require(paster.send(pasterSetup))
        paster.pump()
        #expect(!paster.drainEvents().contains { $0.objectId == 7 })

        let focused = try #require(surface(in: runtime.compositor, withWireObjectID: 6))
        seat.keyboardEnter(focused)
        runtime.router.flushClients()
        let events = paster.drainEvents()
        let offer = try #require(WireMessage.first(events, object: 7, opcode: 0))
        let mime = try #require(WireMessage.first(events, object: offer.u32(0), opcode: 0))
        #expect(mime.string(0) == "text/plain")
        let selection = try #require(WireMessage.first(events, object: 7, opcode: 5))
        #expect(selection.u32(0) == offer.u32(0))
    }

    /// The client that holds keyboard focus sets the selection whatever
    /// serial it quotes: a terminal copies for a program it runs long after
    /// the last key, quoting a serial that names no input. A client without
    /// focus that quotes no button or touch of its own sets nothing.
    @Test func theClientWithKeyboardFocusSetsTheSelection() throws {
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let runtime = try #require(graph.routerRuntime(author: author))
        runtime.seat.updateCapabilities(pointer: true, keyboard: true, touch: false)
        /// A serial the seat never gave any client.
        let unissued: UInt32 = 3_000_000

        /// A client with a surface (6), a source (7) offering `mimeType`,
        /// and a data device (8).
        func client(offering mimeType: String) throws -> WaylandTestClient {
            let client = try #require(WaylandTestClient(display: runtime.router.display))
            var setup = WireBuilder()
            let globals = client.globals()
            try bind(&setup, "wl_seat", 3, globals)
            try bind(&setup, "wl_compositor", 4, globals)
            try bind(&setup, "wl_data_device_manager", 5, globals)
            setup.message(object: 4, opcode: 0) { $0.newId(6) }
            setup.message(object: 5, opcode: 0) { $0.newId(7) }
            setup.message(object: 5, opcode: 1) {
                $0.newId(8)
                $0.object(3)
            }
            setup.message(object: 7, opcode: 0) { $0.string(mimeType) }
            try #require(client.send(setup))
            client.pump()
            return client
        }
        func setSelection(_ client: WaylandTestClient) throws {
            var request = WireBuilder()
            request.message(object: 8, opcode: 1) {
                $0.object(7)
                $0.uint(unissued)
            }
            try #require(client.send(request))
            client.pump()
        }

        let focused = try client(offering: "text/focused")
        defer { focused.destroy() }
        // Looked up while it is the only surface with wire id 6.
        let focusedSurface = try #require(surface(in: runtime.compositor, withWireObjectID: 6))
        let background = try client(offering: "text/background")
        defer { background.destroy() }
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: focusedSurface.objectId)

        try setSelection(background)
        #expect(runtime.dataDevice.currentSelection == nil)
        try setSelection(focused)
        #expect(runtime.dataDevice.currentSelection?.selectionMimeTypes == ["text/focused"])
        try setSelection(background)
        #expect(runtime.dataDevice.currentSelection?.selectionMimeTypes == ["text/focused"])

        // GTK 3 offers one more type once its source is the selection, and
        // sets it again: the types are announced anew.
        _ = focused.drainEvents()
        var more = WireBuilder()
        more.message(object: 7, opcode: 0) { $0.string("SAVE_TARGETS") }
        try #require(focused.send(more))
        try setSelection(focused)
        runtime.router.flushClients()
        let events = focused.drainEvents()
        #expect(WireMessage.first(events, object: 1, opcode: 0) == nil, "disconnected")
        #expect(WireMessage.first(events, object: 7, opcode: 2) == nil, "cancelled")
        let offer = try #require(WireMessage.first(events, object: 8, opcode: 0)).u32(0)
        #expect(
            events.filter { $0.objectId == offer && $0.opcode == 0 }.map { $0.string(0) }
                == ["text/focused", "SAVE_TARGETS"])

        // Once another client's copy replaced it, its source stays replaced.
        let backgroundSurface = try #require(
            runtime.compositor.liveSurfaceIDs.lazy
                .compactMap { runtime.compositor.surface(id: $0) }
                .first { $0 !== focusedSurface })
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: backgroundSurface.objectId)
        try setSelection(background)
        runtime.seatDriver.setKeyboardFocus(toSurfaceId: focusedSurface.objectId)
        try setSelection(focused)
        #expect(runtime.dataDevice.currentSelection?.selectionMimeTypes == ["text/background"])
        runtime.router.flushClients()
        #expect(WireMessage.first(focused.drainEvents(), object: 1, opcode: 0) == nil)
    }
}
