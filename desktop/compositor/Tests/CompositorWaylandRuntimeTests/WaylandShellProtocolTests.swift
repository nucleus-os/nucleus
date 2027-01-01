import CompositorServer
import CompositorServerTypes
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch
import WaylandTestSupport

@testable import CompositorWaylandRuntime

extension WaylandProtocolConformanceTests {
    private final class ShellProbe: XdgShellDelegate, LayerShellDelegate, SurfaceSceneDelegate {
        let compositor: WlCompositor
        init(compositor: WlCompositor) { self.compositor = compositor }
        // Publish the same logical extent as the scene driver without a GPU upload.
        func surfaceCommitted(_ commit: SurfaceCommit) {
            guard let surface = compositor.surface(id: commit.surfaceID.rawValue) else { return }
            surface.committedLogicalWidth = commit.logicalContentSize.width
            surface.committedLogicalHeight = commit.logicalContentSize.height
        }
        func surfaceDestroyed(surfaceID: WlSurfaceID, clientSurfaceID: UInt32) {}
        func surfaceOutputsChanged(_ surface: WlSurface) {}
        func surfaceChildrenMoved(_ surface: WlSurface) {}

        var initialSerial: UInt32?
        var mappedSerial: UInt32?
        var maximized = false
        var title: String?
        weak var top: XdgToplevel?
        weak var panel: ZwlrLayerSurface?

        func configure(for toplevel: XdgToplevel, initial: Bool) -> XdgToplevelConfigure {
            if initial { return XdgToplevelConfigure(states: [5, 6, 7, 8]) }
            return XdgToplevelConfigure(width: 800, height: 600, states: maximized ? [1, 4] : [4])
        }
        func toplevelConfigureSent(
            _ toplevel: XdgToplevel, serial: XdgConfigureSerial, initial: Bool
        ) {
            if initial { initialSerial = serial.rawValue }
        }
        func toplevelDidCommit(
            _ toplevel: XdgToplevel, ackedSerial: XdgConfigureSerial, hasBuffer: Bool
        ) {
            top = toplevel
            if hasBuffer { mappedSerial = ackedSerial.rawValue }
        }
        func toplevelDidRequest(_ toplevel: XdgToplevel, _ request: XdgToplevelRequest) {
            switch request {
            case .setTitle(let value): title = value
            case .setMaximized(let value): maximized = value
            default: break
            }
        }
        func authorizeInteractiveRequest(
            _ toplevel: XdgToplevel, seat: WlSeat, seatClientID: WaylandClientID, serial: UInt32
        ) -> Bool { false }
        func toplevelWillDestroy(_ toplevel: XdgToplevel) {}
        func resolvePopup(
            _ popup: XdgPopup, positioner: XdgPositionerSnapshot, base: WlRect
        ) -> WlRect { base }
        func authorizePopupGrab(
            _ popup: XdgPopup, seat: WlSeat, seatClientID: WaylandClientID, serial: UInt32
        ) -> Bool { false }
        func defaultLayerOutputID() -> UInt64 { 77 }
        func defaultLayerOutputRect() -> WlRect? { WlRect(x: 0, y: 0, width: 1920, height: 1080) }
        func layerSurfaceMapped(_ surface: ZwlrLayerSurface) { panel = surface }
        func layerSurfaceUnmapped(surfaceID: UInt32) { panel = nil }
    }

    @Test func delayedConfigureAckReleasesOnlyTheSupersededPrefix() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let probe = ShellProbe(compositor: compositor)
        let shell = XdgShell(display: router.display)
        shell.delegate = probe
        shell.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        let survivor = try #require(WaylandTestClient(display: router.display))
        defer {
            client.destroy()
            survivor.destroy()
        }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", 3, globals)
        try bind(&setup, "xdg_wm_base", 4, globals)
        setup.message(object: 3, opcode: 0) { $0.newId(5) }
        setup.message(object: 4, opcode: 2) {
            $0.newId(6)
            $0.object(5)
        }
        setup.message(object: 6, opcode: 1) { $0.newId(7) }
        setup.message(object: 5, opcode: 6) { _ in }
        try #require(client.send(setup))
        client.pump()
        let role = try #require(surface(in: compositor, withWireObjectID: 5)?.role as? XdgSurface)
        var serials = [try #require(probe.initialSerial)]
        _ = client.drainEvents()
        // Drain output between bursts so the configure ledger is the limiting resource.
        func issue(_ count: Int) throws {
            for start in stride(from: 0, to: count, by: 64) {
                let burst = min(64, count - start)
                for _ in 0..<burst { role.configureToplevel(initial: false) }
                client.pump()
                let events = client.drainEvents().filter { $0.objectId == 6 && $0.opcode == 0 }
                try #require(events.count == burst)
                serials.append(contentsOf: events.map { $0.u32(0) })
            }
        }
        try issue(1023)
        var ack = WireBuilder()
        ack.message(object: 6, opcode: 4) { $0.uint(serials[512]) }
        try #require(client.send(ack))
        client.pump()
        // 512 superseded, one selected for commit and 511 still outstanding.
        try issue(512)
        role.configureToplevel(initial: false)
        client.pump()
        let terminal = client.drainEvents()
        #expect(WireError.first(terminal)?.code == 2)
        #expect(!terminal.contains { $0.objectId == 7 })
        #expect(client.serverClosedConnection())
        #expect(survivor.globals().contains { $0.interface == "xdg_wm_base" })
    }

    @Test(arguments: [UInt32(0), UInt32(2)])
    func onlyAnOutputFillingBackgroundSharesTheScreenEdges(layer: UInt32) throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let probe = ShellProbe(compositor: compositor)
        compositor.sceneDelegate = probe
        let layers = ZwlrLayerShell(display: router.display)
        layers.delegate = probe
        layers.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", 3, globals)
        try bind(&setup, "zwlr_layer_shell_v1", 4, globals)
        try bind(&setup, "wl_shm", 5, globals)
        setup.message(object: 3, opcode: 0) { $0.newId(6) }
        setup.message(object: 4, opcode: 0) {
            $0.newId(7)
            $0.object(6)
            $0.object(0)
            $0.uint(layer)
            $0.string("arbitrary")
        }
        setup.message(object: 7, opcode: 1) { $0.uint(15) }
        setup.message(object: 6, opcode: 6) { _ in }
        try #require(client.send(setup))
        client.pump()
        let config = try #require(WireMessage.first(client.drainEvents(), object: 7, opcode: 0))
        var map = WireBuilder()
        map.message(object: 7, opcode: 6) { $0.uint(config.u32(0)) }
        let buffer = try appendShmBuffer(
            &map, shmId: 5, poolId: 8, bufId: 9,
            width: 1920, height: 1080, stride: 7680, format: 0)
        map.message(object: 6, opcode: 1) {
            $0.object(9)
            $0.int(0)
            $0.int(0)
        }
        map.message(object: 6, opcode: 6) { _ in }
        try client.send(map, fds: buffer)
        client.pump()
        let panel = try #require(probe.panel)
        #expect(panel.isOutputBackground == (layer == 0))
        var resize = WireBuilder()
        resize.message(object: 7, opcode: 0) {
            $0.uint(1920)
            $0.uint(30)
        }
        resize.message(object: 6, opcode: 6) { _ in }
        try #require(client.send(resize))
        client.pump()
        #expect(WireError.first(client.drainEvents()) == nil)
        #expect(!panel.isOutputBackground)
    }

    @Test(arguments: [false, true])
    func configuredParentMapsAndPlacesPopup(layer: Bool) throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let probe = ShellProbe(compositor: compositor)
        compositor.sceneDelegate = probe
        let shell = XdgShell(display: router.display)
        shell.delegate = probe
        shell.register(in: router)
        let layers = ZwlrLayerShell(display: router.display)
        layers.delegate = probe
        layers.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", 3, globals)
        try bind(&setup, "xdg_wm_base", 4, globals)
        try bind(&setup, "wl_shm", 5, globals)
        setup.message(object: 3, opcode: 0) { $0.newId(6) }
        if layer {
            try bind(&setup, "zwlr_layer_shell_v1", 7, globals)
            setup.message(object: 7, opcode: 0) {
                $0.newId(8)
                $0.object(6)
                $0.object(0)
                $0.uint(2)
                $0.string("panel")
            }
            setup.message(object: 8, opcode: 1) { $0.uint(1 | 4 | 8) }
            setup.message(object: 8, opcode: 0) {
                $0.uint(0)
                $0.uint(30)
            }
            setup.message(object: 8, opcode: 2) { $0.int(30) }
        } else {
            setup.message(object: 4, opcode: 2) {
                $0.newId(7)
                $0.object(6)
            }
            setup.message(object: 7, opcode: 1) { $0.newId(8) }
        }
        setup.message(object: 6, opcode: 6) { _ in }
        try #require(client.send(setup))
        client.pump()
        let initial = client.drainEvents()
        let config = try #require(WireMessage.first(initial, object: 8, opcode: 0))
        var map = WireBuilder()
        if layer {
            #expect(config.u32(4) == 1920)
            #expect(config.u32(8) == 30)
            map.message(object: 8, opcode: 6) { $0.uint(config.u32(0)) }
        } else {
            #expect([0, 4, 8].map { config.u32($0) } == [0, 0, 16])
            #expect([12, 16, 20, 24].map { config.u32($0) } == [5, 6, 7, 8])
            let serial = try #require(WireMessage.first(initial, object: 7, opcode: 0)).u32(0)
            #expect(probe.initialSerial == serial)
            map.message(object: 7, opcode: 4) { $0.uint(serial) }
        }
        let buffer = try appendShmBuffer(
            &map, shmId: 5, poolId: 9, bufId: 10,
            width: 1920, height: 30, stride: 7680, format: 0)
        map.message(object: 6, opcode: 1) {
            $0.object(10)
            $0.int(0)
            $0.int(0)
        }
        map.message(object: 6, opcode: 6) { _ in }
        try client.send(map, fds: buffer)
        client.pump()
        #expect(WireError.first(client.drainEvents()) == nil)
        if layer {
            #expect(probe.panel?.namespace == "panel")
            // A null attachment ends this configure epoch. A second
            // bufferless commit must obtain a fresh serial before remap.
            var unmap = WireBuilder()
            unmap.message(object: 6, opcode: 1) {
                $0.object(0)
                $0.int(0)
                $0.int(0)
            }
            unmap.message(object: 6, opcode: 6) { _ in }
            try #require(client.send(unmap))
            client.pump()
            #expect(probe.panel == nil)
            _ = client.drainEvents()
            var restart = WireBuilder()
            restart.message(object: 8, opcode: 0) {
                $0.uint(1920)
                $0.uint(30)
            }
            restart.message(object: 6, opcode: 6) { _ in }
            try #require(client.send(restart))
            client.pump()
            let fresh = try #require(WireMessage.first(client.drainEvents(), object: 8, opcode: 0))
            #expect(fresh.u32(0) != config.u32(0))
            var remap = WireBuilder()
            remap.message(object: 8, opcode: 6) { $0.uint(fresh.u32(0)) }
            remap.message(object: 6, opcode: 1) {
                $0.object(10)
                $0.int(0)
                $0.int(0)
            }
            remap.message(object: 6, opcode: 6) { _ in }
            try #require(client.send(remap))
            client.pump()
            #expect(WireError.first(client.drainEvents()) == nil)
            #expect(probe.panel?.arrangement.exclusiveZone == 0)
        } else {
            try #require(probe.mappedSerial != nil)
            #expect(probe.mappedSerial == probe.initialSerial)
            var change = WireBuilder()
            change.message(object: 8, opcode: 2) { $0.string("hello") }
            change.message(object: 8, opcode: 9) { _ in }
            try #require(client.send(change))
            client.pump()
            #expect(probe.title == "hello")
            #expect(probe.maximized)
            let revised = try #require(
                WireMessage.first(client.drainEvents(), object: 8, opcode: 0))
            #expect([0, 4, 8, 12, 16].map { revised.u32($0) } == [800, 600, 8, 1, 4])
        }
        var popup = WireBuilder()
        popup.message(object: 4, opcode: 1) { $0.newId(11) }
        popup.message(object: 11, opcode: 1) {
            $0.int(100)
            $0.int(50)
        }
        popup.message(object: 11, opcode: 2) {
            $0.int(0)
            $0.int(0)
            $0.int(200)
            $0.int(30)
        }
        popup.message(object: 11, opcode: 3) { $0.uint(6) }
        popup.message(object: 11, opcode: 4) { $0.uint(8) }
        popup.message(object: 3, opcode: 0) { $0.newId(12) }
        popup.message(object: 4, opcode: 2) {
            $0.newId(13)
            $0.object(12)
        }
        // Put the popup beyond one disconnect turn even on a fast host.
        for id in UInt32(14)..<46 {
            popup.message(object: 3, opcode: 1) { $0.newId(id) }
        }
        let popupID: UInt32 = 46
        popup.message(object: 13, opcode: 2) {
            $0.newId(popupID)
            $0.object(layer ? 0 : 7)
            $0.object(11)
        }
        try #require(client.send(popup))
        client.pump()
        let events = client.drainEvents()
        let geometry = try #require(WireMessage.first(events, object: popupID, opcode: 0))
        #expect([0, 4, 8, 12].map { geometry.i32($0) } == [0, 30, 100, 50])
        let serial = try #require(WireMessage.first(events, object: 13, opcode: 0)).u32(0)
        if layer {
            var adopt = WireBuilder()
            adopt.message(object: 8, opcode: 5) { $0.object(popupID) }
            try #require(client.send(adopt))
            client.pump()
            let revised = client.drainEvents()
            #expect(WireMessage.first(revised, object: popupID, opcode: 0) != nil)
            let next = try #require(WireMessage.first(revised, object: 13, opcode: 0))
            #expect(next.u32(0) != serial)
            probe.panel?.sendClosed()
        } else {
            probe.top?.sendClose()
        }
        #expect(WireMessage.first(client.drainEvents(), object: 8, opcode: 1) != nil)
        #expect(shell.popupClientCount == 1)
        // An abrupt disconnect has no xdg_popup.destroy request. Drain
        // scheduled owner callbacks before inspecting the popup stack.
        client.destroy()
        client.pump(64) { !router.display.hasRunnableWork }
        #expect(!router.display.hasRunnableWork)
        #expect(shell.popupClientCount == 0)
    }

    private final class ShellAuxProbe: CursorShapeDelegate, XdgActivationDelegate,
        XdgForeignDelegate
    {
        var applied: [UInt32] = []
        var activated: [WlSurfaceID] = []
        var parentID: WlSurfaceID?
        var childID: WlSurfaceID?

        func applyCursorShape(
            _ shape: WpCursorShapeDeviceV1Shape, for client: WaylandClientID?
        ) -> Bool {
            guard cursorShapeName(shape) != nil else { return false }
            applied.append(shape.rawValue)
            return true
        }

        func activateSurface(_ surface: WlSurface?, token: String) {
            if let surface { activated.append(surface.id) }
        }

        func setForeignParent(child: WlSurface, parent: WlSurface?) {
            childID = child.id
            parentID = parent?.id
        }
    }

    @Test func cursorAndActivationRequireTheSeatsOwnSerial() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let seat = graph.seat(display: router.display)
        seat.updateCapabilities(pointer: true, keyboard: true, touch: false)
        seat.register(in: router)
        let probe = ShellAuxProbe()
        let cursor = CursorShapeManager()
        cursor.delegate = probe
        router.addGlobal(
            WpCursorShapeManagerV1Server.global(implementation: cursor, advertisedVersion: 1))
        let manager = XdgActivationManager()
        manager.delegate = probe
        manager.seat = seat
        manager.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", 3, globals)
        try bind(&setup, "wl_seat", 4, globals)
        try bind(&setup, "wp_cursor_shape_manager_v1", 5, globals)
        try bind(&setup, "xdg_activation_v1", 6, globals)
        setup.message(object: 3, opcode: 0) { $0.newId(7) }
        setup.message(object: 4, opcode: 0) { $0.newId(8) }
        setup.message(object: 5, opcode: 1) {
            $0.newId(9)
            $0.object(8)
        }
        try #require(client.send(setup))
        client.pump()
        let target = try #require(surface(in: compositor, withWireObjectID: 7))
        let key = try #require(target.protocolResource?.clientID)
        let enter = seat.pointerEnter(target, surfaceX: 1, surfaceY: 2)
        let serial = seat.pointerButton(
            clientKey: key, surface: target, timeMsec: 100, button: 0x110, state: 1)
        var requests = WireBuilder()
        for value in [enter &- 1, enter] {
            requests.message(object: 9, opcode: 1) {
                $0.uint(value)
                $0.uint(4)
            }
        }
        requests.message(object: 6, opcode: 1) { $0.newId(10) }
        requests.message(object: 10, opcode: 0) {
            $0.uint(serial)
            $0.object(4)
        }
        requests.message(object: 10, opcode: 2) { $0.object(7) }
        requests.message(object: 10, opcode: 3) { _ in }
        try #require(client.send(requests))
        client.pump()
        #expect(probe.applied == [4])
        let token = try #require(
            WireMessage.first(client.drainEvents(), object: 10, opcode: 0)?.string(0))
        var use = WireBuilder()
        for _ in 0..<2 {
            use.message(object: 6, opcode: 2) {
                $0.string(token)
                $0.object(7)
            }
        }
        use.message(object: 9, opcode: 1) {
            $0.uint(enter)
            $0.uint(0)
        }
        try #require(client.send(use))
        client.pump()
        #expect(probe.activated == [target.id])
        let error = try #require(WireError.first(client.drainEvents()))
        #expect(error.objectID == 9)
        #expect(error.code == 1)
    }

    @Test func exportedParentConnectsDifferentClientsWithEqualWireIDs() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let probe = ShellAuxProbe()
        let foreign = XdgForeign()
        foreign.delegate = probe
        router.addGlobal(
            ZxdgExporterV2Server.global(
                implementation: foreign, owner: { manager, _ in XdgForeignBinding(manager) }))
        router.addGlobal(
            ZxdgImporterV2Server.global(
                implementation: foreign, owner: { manager, _ in XdgForeignBinding(manager) }))
        func connect(_ interface: String) throws -> WaylandTestClient {
            let client = try #require(WaylandTestClient(display: router.display))
            let globals = client.globals()
            var setup = WireBuilder()
            try bind(&setup, "wl_compositor", 3, globals)
            try bind(&setup, interface, 4, globals)
            setup.message(object: 3, opcode: 0) { $0.newId(5) }
            try #require(client.send(setup))
            client.pump()
            return client
        }
        let exporter = try connect("zxdg_exporter_v2")
        defer { exporter.destroy() }
        let parent = try #require(compositor.liveSurfaceIDs.first)
        var export = WireBuilder()
        export.message(object: 4, opcode: 1) {
            $0.newId(6)
            $0.object(5)
        }
        try #require(exporter.send(export))
        exporter.pump()
        let handle = try #require(
            WireMessage.first(exporter.drainEvents(), object: 6, opcode: 0)?.string(0))
        let importer = try connect("zxdg_importer_v2")
        defer { importer.destroy() }
        let child = try #require(compositor.liveSurfaceIDs.first { $0 != parent })
        var attach = WireBuilder()
        attach.message(object: 4, opcode: 1) {
            $0.newId(6)
            $0.string(handle)
        }
        attach.message(object: 6, opcode: 1) { $0.object(5) }
        try #require(importer.send(attach))
        importer.pump()
        #expect(probe.childID?.rawValue == child)
        #expect(probe.parentID?.rawValue == parent)
    }

    @Test(arguments: [UInt32(2), UInt32(3)])
    func outputNamesAndCompletionFollowBoundVersion(version: UInt32) throws {
        let router = try #require(BitmeadowWaylandRouter())
        let output = WlOutput(
            state: testOutput(
                id: 1, x: 50, y: 20, pixelWidth: 1920,
                pixelHeight: 1080, fractionalScale: 2, name: "DP-1"))
        try #require(output.register(in: router))
        XdgOutputManager().register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        let manager = try #require(globals.first { $0.interface == "zxdg_output_manager_v1" })
        var setup = WireBuilder()
        try bind(&setup, "wl_output", 3, globals)
        setup.message(object: 2, opcode: 0) {
            $0.uint(manager.name)
            $0.string(manager.interface)
            $0.uint(version)
            $0.newId(4)
        }
        try #require(client.send(setup))
        client.pump()
        let advertised = client.drainEvents()
        #expect(advertised.filter { $0.objectId == 3 && $0.opcode == 4 }.count == 1)
        var request = WireBuilder()
        request.message(object: 4, opcode: 1) {
            $0.newId(5)
            $0.object(3)
        }
        try #require(client.send(request))
        client.pump()
        let initial = client.drainEvents()
        let position = try #require(WireMessage.first(initial, object: 5, opcode: 0))
        let size = try #require(WireMessage.first(initial, object: 5, opcode: 1))
        #expect(position.i32(0) == 50 && position.i32(4) == 20)
        #expect(size.i32(0) == 960 && size.i32(4) == 540)
        #expect(initial.filter { $0.objectId == 5 && $0.opcode == 3 }.count == 1)
        #expect(initial.last?.objectId == (version == 3 ? 3 : 5))
        #expect(initial.last?.opcode == 2)
        output.apply(
            testOutput(
                id: 1, x: 100, y: 40, pixelWidth: 1920,
                pixelHeight: 1080, fractionalScale: 2, name: "DP-1"))
        let changed = client.drainEvents()
        #expect(!changed.contains { $0.objectId == 3 && $0.opcode == 4 })
        #expect(!changed.contains { $0.objectId == 5 && $0.opcode == 3 })
        #expect(!changed.contains { $0.objectId == 5 && $0.opcode == 4 })
        #expect(!changed.contains { $0.objectId == 3 && $0.opcode == 5 })
        #expect(
            changed.filter { $0.objectId == 5 && $0.opcode == 2 }.count == (version == 2 ? 1 : 0))
        #expect(changed.last?.objectId == 3)
        #expect(changed.last?.opcode == 2)

        var updated = output.state
        updated.model = "Panel"
        output.apply(updated)
        let descriptions = client.drainEvents()
        #expect(
            WireMessage.first(descriptions, object: 3, opcode: 5)?.string(0) == updated.description)
        let xdg = WireMessage.first(descriptions, object: 5, opcode: 4)
        #expect(xdg?.string(0) == (version == 3 ? updated.description : nil))
    }
}
