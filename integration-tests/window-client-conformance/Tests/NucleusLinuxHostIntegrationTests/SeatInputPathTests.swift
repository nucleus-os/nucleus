#if os(Linux)
import Glibc
import NucleusCompositorRenderRuntime
import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusCompositorWaylandRuntime
import NucleusRenderServerTestSupport
import NucleusTypes
import NucleusUI
import NucleusUITestSupport
import NucleusWindowClientInput
import NucleusWindowClientPasteboard
import NucleusWindowClientRuntime
import NucleusWindowClientWayland
import Testing

import class NucleusUI.Window
import struct NucleusUI.Point
import struct NucleusUI.Rect

/// Every input path an application window has, end to end: a device's event
/// enters the headless compositor's seat, crosses the Wayland protocol to a
/// client, and reaches a NucleusUI view through the input router, as it does
/// for an application on the Linux host.
@MainActor
@Suite(.serialized, .uiContext)
struct SeatInputPathTests {
    private final class RecordingView: View {
        var received: [Event] = []
        override var acceptsFirstResponder: Bool { true }
        override func handleEvent(_ event: Event) -> EventHandling {
            received.append(event)
            return .handled
        }
        func types() -> [EventType] { received.map(\.type) }
    }

    /// A client window on the compositor, with a seat, a router, and a scene
    /// whose window shows `content`.
    @MainActor
    private struct Harness {
        let fixture: WaylandRouterTestFixture
        let client: ShmClient
        let seat: NucleusDesktopSeat
        let router: NucleusDesktopInputRouter
        let scene: WindowScene
        let window: Window
        /// The compositor's frame of the window on the output: its titlebar
        /// above the 400 × 300 content.
        let frame: (x: Double, y: Double, width: Double, height: Double)

        /// The content's center, on the output.
        var center: (x: Double, y: Double) {
            (frame.x + frame.width / 2, frame.y + frame.height - 150)
        }

        func pump() {
            for _ in 0..<4 { client.pump(fixture) }
        }

        func close() {
            router.unregister(surfaceID: client.window.surface.identity)
            client.close(fixture: fixture)
        }
    }

    /// A harness whose window shows the view `make` builds in its scene.
    private func harness<Content: View>(
        _ make: () -> Content
    ) throws -> (Harness, Content) {
        // The compositor sizes a window from its imported buffers, which
        // takes a renderer.
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: try requireRenderNode(),
                outputs: [
                    VirtualOutputBackend.Output(
                        id: 1, name: "Virtual-1", pixelWidth: 1280, pixelHeight: 800)
                ]))
        // A session without libinput declares the devices it feeds itself.
        fixture.desktop.wayland.declareVirtualDevices(pointer: true, keyboard: true, touch: true)
        fixture.desktop.wayland.addTablet(
            TabletDeviceDescriptor(
                id: Self.tabletID, groupID: 1, name: "Virtual Pen Tablet", vendorID: 0x56a,
                productID: 0x1, path: "/dev/input/virtual-tablet"))
        let client = try ShmClient(fixture: fixture, title: "seat-input")
        var configured = false
        client.window.onEvent = { event in
            if case .configured = event { configured = true }
        }
        client.pump(fixture, until: { configured })
        try client.present(
            width: 400, height: 300, logicalWidth: 400, logicalHeight: 300,
            color: [0x40, 0x80, 0xC0, 0xFF])
        let seat = try #require(NucleusDesktopSeat(client: client.connection))
        let router = NucleusDesktopInputRouter(seat: seat, client: client.connection)
        let scene = WindowScene(inMemoryWindows: [])
        let (window, content) = scene.uiContext.construct {
            let content = make()
            let window = Window(title: "Input")
            content.frame = Rect(x: 0, y: 0, width: 400, height: 300)
            window.setContentView(content)
            window.setFrame(Rect(x: 0, y: 0, width: 400, height: 300))
            window.orderFront()
            _ = window.makeFirstResponder(content)
            return (window, content)
        }
        scene.addWindow(window)
        router.register(window: window, forSurface: client.window.surface.identity)
        // Run a second of frames, serving the client between them, so the
        // window has opened at its size.
        let end = fixture.nowNs + 1_000_000_000
        while fixture.nowNs < end {
            client.pump(fixture)
            if !fixture.presentFrame() {
                fixture.run(untilNanoseconds: min(end, fixture.nowNs + 16_000_000))
            }
        }
        client.pump(fixture)
        let placed = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == "seat-input" })
        let harness = Harness(
            fixture: fixture, client: client, seat: seat, router: router, scene: scene,
            window: window,
            frame: (
                placed.frame.x, placed.frame.y, Double(placed.frame.width),
                Double(placed.frame.height)
            ))
        return (harness, content)
    }

    private func requireRenderNode() throws -> String {
        guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        return node
    }

    private static let tabletID = TabletDeviceID(rawValue: 7)
    private static let penID = TabletToolID(rawValue: 9)
    private static let trackpad = NormalizedGestureDeviceID(rawValue: 3)

    // MARK: Pointer, scroll, and keys

    private func movePointer(_ harness: Harness, to point: (x: Double, y: Double), at ns: UInt64) {
        let events = harness.fixture.desktop.server.events
        var record = WireEventRecord(kind: .mouseMoved, timestampNs: ns, x: point.x, y: point.y)
        record.data0 = (point.x - events.cursorX).bitPattern
        record.data1 = (point.y - events.cursorY).bitPattern
        record.data2 = record.data0
        record.data3 = record.data1
        harness.fixture.desktop.wayland.dispatchInputEvent(record, pointerFrame: true)
    }

    private func button(_ harness: Harness, down: Bool, at ns: UInt64) {
        let events = harness.fixture.desktop.server.events
        let record = WireEventRecord(
            kind: down ? .leftMouseDown : .leftMouseUp, timestampNs: ns,
            x: events.cursorX, y: events.cursorY, data0: 0x110, data1: 1)
        harness.fixture.desktop.wayland.dispatchInputEvent(record, pointerFrame: true)
    }

    /// One finger-scroll step of `delta` points; zero ends the scroll, as
    /// libinput reports fingers lifting.
    private func fingerScroll(_ harness: Harness, delta: Double, at ns: UInt64) {
        let events = harness.fixture.desktop.server.events
        let record = WireEventRecord(
            kind: .scrollWheel, timestampNs: ns, x: events.cursorX, y: events.cursorY,
            data0: delta.bitPattern, data1: 0, data2: 0, data3: 1)
        harness.fixture.desktop.wayland.dispatchInputEvent(record, pointerFrame: true)
    }

    @Test func gpuDRM_aPointerMovesClicksAndScrollsAView() throws {
        let (harness, view) = try harness { RecordingView() }
        defer { harness.close() }
        let start = harness.fixture.nowNs
        movePointer(harness, to: harness.center, at: start)
        button(harness, down: true, at: start + 10_000_000)
        button(harness, down: false, at: start + 20_000_000)
        fingerScroll(harness, delta: 12, at: start + 30_000_000)
        harness.pump()

        let types = view.types()
        #expect(types.contains(.pointerMoved))
        #expect(types.contains(.pointerDown))
        #expect(types.contains(.pointerUp))
        let scroll = try #require(view.received.first { $0.type == .scrollWheel })
        #expect(scroll.scrollDeltaY == 12)
        #expect(scroll.scrollSource == .finger)
        // The press landed where the pointer is, in the window's coordinates.
        let press = try #require(view.received.first { $0.type == .pointerDown })
        #expect(abs(press.location.x - 200) <= 1 && abs(press.location.y - 150) <= 1)
    }

    @Test func gpuDRM_aKeyStrokeReachesTheFirstResponder() throws {
        let (harness, view) = try harness { RecordingView() }
        defer { harness.close() }
        // Clicking gives the window keyboard focus.
        let start = harness.fixture.nowNs
        movePointer(harness, to: harness.center, at: start)
        button(harness, down: true, at: start + 10_000_000)
        button(harness, down: false, at: start + 20_000_000)
        harness.pump()
        #expect(harness.scene.keyWindow === harness.window)

        for down in [true, false] {
            let record = WireEventRecord(
                kind: down ? .keyDown : .keyUp, timestampNs: start + 30_000_000,
                data0: 30, data1: 0, data2: down ? 1 : 0)
            harness.fixture.desktop.wayland.dispatchInputEvent(record, pointerFrame: false)
        }
        harness.pump()
        let key = try #require(view.received.first { $0.type == .keyDown })
        #expect(key.keyCode == KeyCode(rawValue: PhysicalKey(linuxEvdevCode: 30).rawValue))
        #expect(key.characters == "a")
        #expect(view.types().contains(.keyUp))
    }

    // MARK: Clipboard

    private func strikeKey(_ harness: Harness, at ns: UInt64) {
        for down in [true, false] {
            let record = WireEventRecord(
                kind: down ? .keyDown : .keyUp, timestampNs: ns,
                data0: 30, data1: 0, data2: down ? 1 : 0)
            harness.fixture.desktop.wayland.dispatchInputEvent(record, pointerFrame: false)
        }
        harness.pump()
    }

    private func selection(
        _ connection: NucleusDesktopConnection, seat: NucleusDesktopSeat
    ) throws -> NucleusDesktopSelectionAdapter {
        let adapter = NucleusDesktopSelectionAdapter(
            client: connection, seat: seat, pollSetDidChange: {},
            diagnosticHandler: { _, _ in })
        return try #require(adapter)
    }

    /// Move whatever transfer bytes are ready, in either direction.
    private func serveTransfers(_ adapters: [NucleusDesktopSelectionAdapter]) {
        for adapter in adapters {
            for descriptor in adapter.pollDescriptors {
                var ready = pollfd(
                    fd: descriptor.fileDescriptor, events: descriptor.events, revents: 0)
                guard unsafe poll(&ready, 1, 0) > 0 else { continue }
                adapter.processPollResult(
                    token: descriptor.token,
                    result: NucleusWindowClientPollResult(revents: ready.revents),
                    nowNanoseconds: 1)
            }
        }
    }

    /// One application copies on the user's keystroke; another, given
    /// keyboard focus, pastes it, through the core data device.
    @Test func gpuDRM_aCopyInOneWindowPastesInTheNextFocused() async throws {
        let (harness, _) = try harness { RecordingView() }
        defer { harness.close() }
        let source = try selection(harness.client.connection, seat: harness.seat)
        defer { source.shutdown() }
        strikeKey(harness, at: harness.fixture.nowNs)
        try await source.writeString("copied across applications")
        harness.pump()

        // A second application opens and takes keyboard focus, and with it
        // the selection.
        let other = try ShmClient(fixture: harness.fixture, title: "seat-input-paste")
        defer { other.close(fixture: harness.fixture) }
        var configured = false
        other.window.onEvent = { event in
            if case .configured = event { configured = true }
        }
        other.pump(harness.fixture, until: { configured })
        try other.present(
            width: 200, height: 100, logicalWidth: 200, logicalHeight: 100,
            color: [0x20, 0x20, 0x20, 0xFF])
        let otherSeat = try #require(NucleusDesktopSeat(client: other.connection))
        let destination = try selection(other.connection, seat: otherSeat)
        defer { destination.shutdown() }
        let end = harness.fixture.nowNs + 1_000_000_000
        while harness.fixture.nowNs < end {
            other.pump(harness.fixture)
            harness.pump()
            if !harness.fixture.presentFrame() {
                harness.fixture.run(
                    untilNanoseconds: min(end, harness.fixture.nowNs + 16_000_000))
            }
        }

        var pasted: Result<String?, PasteboardFailure>?
        Task { @MainActor in
            do throws(PasteboardFailure) {
                pasted = .success(try await destination.readString())
            } catch {
                pasted = .failure(error)
            }
        }
        for _ in 0..<1_024 where pasted == nil {
            other.pump(harness.fixture)
            harness.pump()
            serveTransfers([source, destination])
            await Task.yield()
        }
        #expect(try pasted?.get() == "copied across applications")
    }

    /// A copy the user did not ask for is refused before it reaches the
    /// compositor: only a press this client received authorizes it.
    @Test func gpuDRM_aCopyWithoutAPressIsRefused() async throws {
        let (harness, _) = try harness { RecordingView() }
        defer { harness.close() }
        let source = try selection(harness.client.connection, seat: harness.seat)
        defer { source.shutdown() }
        await #expect(throws: PasteboardFailure.self) {
            try await source.writeString("unasked")
        }
    }

    // MARK: Touch

    @Test func gpuDRM_aFingerArrivesAsATouchSequence() throws {
        let (harness, view) = try harness { RecordingView() }
        defer { harness.close() }
        let center = harness.center
        let start = harness.fixture.nowNs
        let wayland = harness.fixture.desktop.wayland
        for (kind, dx) in [(WireEventKind.touchDown, 0.0), (.touchMotion, 20), (.touchUp, 0)] {
            var record = WireEventRecord(
                kind: kind, timestampNs: start, x: center.x + dx, y: center.y, data0: 0)
            record.data0 = 0
            wayland.dispatchInputEvent(record, pointerFrame: false)
            wayland.dispatchInputEvent(
                WireEventRecord(kind: .touchFrame, timestampNs: start), pointerFrame: false)
        }
        harness.pump()

        let touches = view.received.filter {
            [.touchDown, .touchMoved, .touchUp].contains($0.type)
        }
        #expect(touches.map(\.type) == [.touchDown, .touchMoved, .touchUp])
        guard touches.count == 3 else { return }
        #expect(touches.allSatisfy { $0.pointerTool == .finger })
        #expect(Set(touches.map(\.sequenceID)).count == 1, "one finger is one sequence")
        #expect(abs(touches[1].location.x - touches[0].location.x - 20) <= 1)
    }

    // MARK: Stylus

    @Test func gpuDRM_aPenArrivesAsPointerEventsWithItsPressure() throws {
        let (harness, view) = try harness { RecordingView() }
        defer { harness.close() }
        let center = harness.center
        let start = harness.fixture.nowNs
        let pen = TabletToolDescriptor(
            id: Self.penID, kind: .pen, serial: 42, hardwareID: 0x802,
            capabilities: [.pressure, .tilt])
        let wayland = harness.fixture.desktop.wayland
        func axes(_ pressure: Double, dx: Double = 0) -> TabletAxes {
            TabletAxes(x: center.x + dx, y: center.y, pressure: pressure)
        }
        wayland.dispatchTablet(
            .proximityIn(deviceID: Self.tabletID, tool: pen, timestampNs: start, axes: axes(0)))
        wayland.dispatchTablet(
            .tip(
                deviceID: Self.tabletID, toolID: Self.penID, timestampNs: start + 1_000_000,
                down: true, axes: axes(0.6)))
        wayland.dispatchTablet(
            .axes(
                deviceID: Self.tabletID, toolID: Self.penID, timestampNs: start + 2_000_000,
                axes: axes(0.8, dx: 10)))
        wayland.dispatchTablet(
            .tip(
                deviceID: Self.tabletID, toolID: Self.penID, timestampNs: start + 3_000_000,
                down: false, axes: axes(0, dx: 10)))
        wayland.dispatchTablet(
            .proximityOut(
                deviceID: Self.tabletID, toolID: Self.penID, timestampNs: start + 4_000_000))
        harness.pump()

        let down = try #require(view.received.first { $0.type == .pointerDown })
        #expect(down.pointerTool == .stylus)
        #expect(abs(down.pressure - 0.6) < 0.001)
        let drag = try #require(view.received.first { $0.type == .pointerDragged })
        #expect(abs(drag.pressure - 0.8) < 0.001)
        #expect(view.types().contains(.pointerUp))
        #expect(view.types().last == .pointerExited, "the pen leaving exits the view")
    }

    // MARK: Trackpad gestures

    @Test func gpuDRM_aPinchArrivesAsMagnifyAndRotate() throws {
        let (harness, view) = try harness { RecordingView() }
        defer { harness.close() }
        let start = harness.fixture.nowNs
        movePointer(harness, to: harness.center, at: start)
        let sequence = NormalizedGestureSequence(
            deviceID: Self.trackpad, kind: .pinch, fingerCount: 2)
        let wayland = harness.fixture.desktop.wayland
        wayland.dispatchGesture(.began(sequence: sequence, timestampNs: start + 1_000_000))
        wayland.dispatchGesture(
            .pinchUpdated(
                sequence: sequence, timestampNs: start + 2_000_000, deltaX: 0, deltaY: 0,
                scale: 1.25, rotationDegrees: 10))
        wayland.dispatchGesture(
            .ended(sequence: sequence, timestampNs: start + 3_000_000, cancelled: false))
        harness.pump()

        let magnify = view.received.filter { $0.type == .magnify }
        let rotate = view.received.filter { $0.type == .rotate }
        #expect(magnify.first?.scrollPhase == .began)
        #expect(magnify.last?.scrollPhase == .ended)
        #expect(abs(magnify.map(\.magnification).reduce(0, +) - 0.25) < 0.001)
        #expect(abs(rotate.map(\.rotation).reduce(0, +) + 10) < 0.001)
    }

    @Test func gpuDRM_fingersRestingOnTheTrackpadStopAFling() throws {
        let (harness, scroll) = try harness { () -> ScrollView in
            let scroll = ScrollView()
            let content = View()
            content.frame = Rect(x: 0, y: 0, width: 400, height: 4_000)
            scroll.documentView = content
            return scroll
        }
        defer { harness.close() }

        let start = harness.fixture.nowNs
        movePointer(harness, to: harness.center, at: start)
        fingerScroll(harness, delta: 10, at: start + 100_000_000)
        fingerScroll(harness, delta: 20, at: start + 200_000_000)
        fingerScroll(harness, delta: 0, at: start + 200_000_000)
        harness.pump()
        #expect(scroll.interactionPhase == .decelerating)

        let time = start / 1_000_000 * 1_000_000 + 300_000_000
        _ = harness.scene.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: time))
        let touched = scroll.contentOffset.y

        let hold = NormalizedGestureSequence(deviceID: Self.trackpad, kind: .hold, fingerCount: 2)
        harness.fixture.desktop.wayland.dispatchGesture(
            .began(sequence: hold, timestampNs: start + 300_000_000))
        harness.pump()
        #expect(scroll.interactionPhase == .idle)
        _ = harness.scene.uiContext.advanceFrame(
            FrameTime(targetPresentationNanoseconds: time + 1_000_000_000))
        #expect(scroll.contentOffset.y == touched)
    }
}
#endif
