import CompositorServer
import CompositorServerTypes
import CompositorWindowManager
import CompositorWindowScene
import Layers
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorInput
@testable import CompositorWaylandRuntime

/// A router graph with one output and a wire client whose `wl_keyboard`
/// reports every focus change.
@MainActor
private final class FocusScene {
    static let output: UInt64 = 1
    static let keyboardEnter: UInt16 = 1
    static let keyboardLeave: UInt16 = 2

    let graph = WaylandTestGraph()
    let runtime: WaylandRouterRuntime
    let client: WaylandTestClient
    let keyboard: UInt32 = 5
    private let compositorObject: UInt32 = 3
    private var nextObjectID: UInt32 = 6

    var server: BitmeadowCompositorServer { graph.server }
    var seatDriver: RouterSeatDriver { runtime.seatDriver }

    init() throws {
        let sink = InMemoryCommitSink()
        runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        graph.server.applyDisplay(
            OutputState(id: Self.output, name: "Test", mode: mode), primary: true)

        runtime.seat.updateCapabilities(pointer: false, keyboard: true, touch: false)
        client = try #require(WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        var setup = WireBuilder()
        for (interface, id) in [("wl_compositor", compositorObject), ("wl_seat", UInt32(4))] {
            let global = try #require(globals.first { $0.interface == interface })
            setup.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(global.version)
                $0.newId(id)
            }
        }
        setup.request(object: 4, opcode: WlSeatRequestOpcode.getKeyboard) { $0.newId(keyboard) }
        client.send(setup)
        client.pump()
        _ = client.drainEvents()
    }

    /// Maps an application window whose root surface is a new wire surface,
    /// stacked on top, and returns its surface's object id and its model.
    func mapWindow(
        source: WindowSource = .xdg
    ) throws -> (surface: UInt32, wire: UInt32, window: Window) {
        let (wire, surface) = try makeSurface()
        let id =
            source == .xwayland
            ? graph.windowManager.xwaylandCreated(
                x11WindowID: UInt64(surface.objectId), overrideRedirect: false,
                wantsKeyboardFocus: true)
            : graph.windowManager.xdgCreated(
                xdgToplevelID: XdgToplevelID(UInt64(surface.objectId)))
        let window = try #require(server.window(id: id))
        window.managedAppWindow = true
        window.surfaceObjectId = surface.objectId
        window.setFrame(WindowRect(x: 40, y: 40, width: 200, height: 100))
        window.mapped = true
        return (surface.objectId, wire, window)
    }

    /// Maps an application window on `output` and puts it on one of that
    /// output's workspaces.
    func mapWindow(
        on space: SpaceID, output: DisplayID = FocusScene.output
    ) throws -> (surface: UInt32, wire: UInt32, window: Window) {
        let mapped = try mapWindow()
        mapped.window.currentOutputID = output
        try #require(server.spaces.assign(window: mapped.window.id, toSpace: space))
        return mapped
    }

    /// Maps a session lock's surface covering the output, as its first
    /// buffer does, and returns its surface's object id and wire id.
    func mapLockSurface() throws -> (surface: UInt32, wire: UInt32) {
        let (wire, surface) = try makeSurface()
        let id = graph.windowManager.lockSurfaceCreated(surfaceObjectId: surface.objectId)
        let window = try #require(server.window(id: id))
        window.setFrame(WindowRect(x: 0, y: 0, width: 640, height: 480))
        window.mapped = true
        runtime.sessionLockDriver.sessionLockSurfaceMapped(surface, output: nil)
        return (surface.objectId, wire)
    }

    /// A new wire surface and the server's object for it.
    private func makeSurface() throws -> (wire: UInt32, surface: WlSurface) {
        let wire = nextObjectID
        nextObjectID += 1
        var request = WireBuilder()
        request.message(object: compositorObject, opcode: 0) { $0.newId(wire) }
        client.send(request)
        client.pump()
        let surface = try #require(
            runtime.compositor.liveSurfaceIDs.lazy
                .compactMap { self.runtime.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == wire })
        return (wire, surface)
    }

    /// Bind a new `wl_keyboard` and return its object id.
    func bindKeyboard() -> UInt32 {
        let id = nextObjectID
        nextObjectID += 1
        var request = WireBuilder()
        request.request(object: 4, opcode: WlSeatRequestOpcode.getKeyboard) { $0.newId(id) }
        client.send(request)
        client.pump()
        return id
    }

    /// The `wl_keyboard` enter and leave events the client received on
    /// `keyboard`, the first one it bound unless named, in order, as the wire
    /// surface each names.
    func focusEvents(keyboard: UInt32? = nil) -> [String] {
        let keyboard = keyboard ?? self.keyboard
        runtime.router.flushClients()
        client.pump()
        return client.drainEvents().compactMap { message in
            guard message.objectId == keyboard else { return nil }
            switch message.opcode {
            case Self.keyboardEnter: return "enter \(message.u32(4))"
            case Self.keyboardLeave: return "leave \(message.u32(4))"
            default: return nil
            }
        }
    }

    func redrawQueued() -> Bool {
        guard let display = server.layout.display(id: Self.output) else { return false }
        return display.clock.hasDemand
    }
}

/// Keyboard focus has one owner: every change goes through the seat driver,
/// which keeps the seat focus, the model's focused window, and the wire in
/// step, whatever path made it.
@Suite(.serialized)
@MainActor
struct KeyboardFocusTests {
    @Test func focusReturnsToAWindowAfterAnotherPathMovedItAway() throws {
        let scene = try FocusScene()
        let first = try scene.mapWindow()
        let second = try scene.mapWindow()

        scene.seatDriver.setKeyboardFocus(toSurfaceId: first.surface)
        // A click focuses through input dispatch's path.
        scene.runtime.windowDriver.activate(surfaceId: second.surface)
        scene.seatDriver.setKeyboardFocus(toSurfaceId: first.surface)

        #expect(
            scene.focusEvents() == [
                "enter \(first.wire)", "leave \(first.wire)", "enter \(second.wire)",
                "leave \(second.wire)", "enter \(first.wire)",
            ])
        #expect(scene.server.seatFocus.keyboardSurfaceID == UInt64(first.surface))
        #expect(scene.server.windows.focusedWindow?.id == first.window.id)
    }

    @Test func unmappingAnUnfocusedSurfaceLeavesFocusAlone() throws {
        let scene = try FocusScene()
        let first = try scene.mapWindow()
        let second = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: first.surface)
        scene.seatDriver.setKeyboardFocus(toSurfaceId: second.surface)

        scene.seatDriver.surfaceUnmapped(surfaceId: first.surface)

        #expect(scene.server.seatFocus.keyboardSurfaceID == UInt64(second.surface))
    }

    /// A dialog that closes gives the keyboard back to the window it was over.
    @Test func theNextWindowBecomesKeyWhenTheKeyWindowCloses() throws {
        let scene = try FocusScene()
        let back = try scene.mapWindow()
        let front = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: front.surface)
        _ = scene.focusEvents()

        front.window.mapped = false
        scene.seatDriver.surfaceUnmapped(surfaceId: front.surface)

        #expect(scene.focusEvents() == ["leave \(front.wire)", "enter \(back.wire)"])
        #expect(scene.server.windows.focusedWindow?.id == back.window.id)

        back.window.mapped = false
        scene.seatDriver.surfaceUnmapped(surfaceId: back.surface)
        #expect(scene.server.seatFocus.keyboardSurfaceID == 0)
    }

    /// An X client reads its menu's keys through a grab, for which its window
    /// has to stay key.
    @Test func aPressInAnXMenuLeavesItsWindowKey() throws {
        let scene = try FocusScene()
        let window = try scene.mapWindow(source: .xwayland)
        let menu = try scene.mapWindow(source: .xwayland)
        menu.window.managedAppWindow = false
        menu.window.wantsKeyboardFocus = false
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)

        #expect(!scene.runtime.windowDriver.focusSurfaceForPress(surfaceId: menu.surface))
        #expect(scene.server.windows.focusedWindow?.id == window.window.id)
    }

    @Test func minimizingTheFocusedWindowFocusesTheNextAndRedraws() throws {
        let scene = try FocusScene()
        let back = try scene.mapWindow()
        let front = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: front.surface)
        _ = scene.focusEvents()

        #expect(scene.runtime.windowDriver.minimize(windowId: front.window.id))

        #expect(front.window.minimized)
        #expect(scene.focusEvents() == ["leave \(front.wire)", "enter \(back.wire)"])
        #expect(scene.server.windows.focusedWindow?.id == back.window.id)
        #expect(scene.redrawQueued(), "the window must leave the screen on a new frame")
    }

    @Test func minimizingTheLastWindowClearsFocusEverywhere() throws {
        let scene = try FocusScene()
        let only = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: only.surface)
        _ = scene.focusEvents()

        scene.runtime.windowDriver.minimize(windowId: only.window.id)

        #expect(scene.focusEvents() == ["leave \(only.wire)"])
        #expect(scene.server.seatFocus.keyboardSurfaceID == 0)
        #expect(scene.server.windows.focusedWindow == nil)
    }

    @Test func minimizingAnUnfocusedWindowKeepsFocus() throws {
        let scene = try FocusScene()
        let back = try scene.mapWindow()
        let front = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: front.surface)
        _ = scene.focusEvents()

        scene.runtime.windowDriver.minimize(windowId: back.window.id)

        #expect(scene.focusEvents().isEmpty)
        #expect(scene.server.seatFocus.keyboardSurfaceID == UInt64(front.surface))
    }

    /// Switching workspaces gives the keyboard to the frontmost window of the
    /// one that shows, and an empty one takes it from the window that went.
    @Test func switchingWorkspacesMovesTheKeyboardToAWindowThatShows() throws {
        let scene = try FocusScene()
        let spaces = scene.server.spaces
        let first = try #require(spaces.activeSpace(forDisplay: FocusScene.output))
        let second = spaces.appendWorkspace(onOutput: FocusScene.output)
        let empty = spaces.appendWorkspace(onOutput: FocusScene.output)
        let back = try scene.mapWindow(on: first)
        let front = try scene.mapWindow(on: first)
        let other = try scene.mapWindow(on: second)
        scene.seatDriver.setKeyboardFocus(toSurfaceId: back.surface)
        _ = scene.focusEvents()

        #expect(spaces.setActiveSpace(second, forDisplay: FocusScene.output))
        #expect(scene.focusEvents() == ["leave \(back.wire)", "enter \(other.wire)"])

        #expect(spaces.setActiveSpace(empty, forDisplay: FocusScene.output))
        #expect(scene.focusEvents() == ["leave \(other.wire)"])
        #expect(scene.server.windows.focusedWindow == nil)

        #expect(spaces.setActiveSpace(first, forDisplay: FocusScene.output))
        #expect(scene.focusEvents() == ["enter \(front.wire)"])
        #expect(scene.server.windows.focusedWindow?.id == front.window.id)
    }

    @Test func movingTheFocusedWindowToAHiddenWorkspaceFocusesTheNext() throws {
        let scene = try FocusScene()
        let spaces = scene.server.spaces
        let shown = try #require(spaces.activeSpace(forDisplay: FocusScene.output))
        let hidden = spaces.appendWorkspace(onOutput: FocusScene.output)
        let back = try scene.mapWindow(on: shown)
        let front = try scene.mapWindow(on: shown)
        scene.seatDriver.setKeyboardFocus(toSurfaceId: front.surface)
        _ = scene.focusEvents()

        #expect(spaces.assign(window: front.window.id, toSpace: hidden))
        #expect(scene.focusEvents() == ["leave \(front.wire)", "enter \(back.wire)"])

        // Moving a window that does not hold the keyboard leaves it alone.
        let third = try scene.mapWindow(on: shown)
        #expect(spaces.assign(window: third.window.id, toSpace: hidden))
        #expect(scene.focusEvents().isEmpty)
    }

    /// Switching one output to an empty workspace takes the keyboard from no
    /// window of another output.
    @Test func anEmptyWorkspaceLeavesTheKeyboardOnAnotherOutput() throws {
        let scene = try FocusScene()
        let spaces = scene.server.spaces
        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        scene.server.applyDisplay(
            OutputState(id: 2, name: "Second", mode: mode, logicalX: 640, logicalY: 0))
        let window = try scene.mapWindow(
            on: try #require(spaces.activeSpace(forDisplay: FocusScene.output)))
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)
        _ = scene.focusEvents()

        #expect(spaces.setActiveSpace(spaces.appendWorkspace(onOutput: 2), forDisplay: 2))

        #expect(scene.focusEvents().isEmpty)
        #expect(scene.server.windows.focusedWindow?.id == window.window.id)
    }

    /// A taskbar's activation of a window on another workspace shows that
    /// workspace and gives the window the keyboard.
    @Test func activatingAWindowShowsItsWorkspace() throws {
        let scene = try FocusScene()
        let spaces = scene.server.spaces
        let first = try #require(spaces.activeSpace(forDisplay: FocusScene.output))
        let second = spaces.appendWorkspace(onOutput: FocusScene.output)
        let shown = try scene.mapWindow(on: first)
        let wanted = try scene.mapWindow(on: second)
        _ = try scene.mapWindow(on: second)
        scene.seatDriver.setKeyboardFocus(toSurfaceId: shown.surface)
        _ = scene.focusEvents()

        scene.runtime.windowDriver.foreignActivate(windowID: wanted.window.id)

        #expect(spaces.activeSpace(forDisplay: FocusScene.output) == second)
        #expect(scene.focusEvents() == ["leave \(shown.wire)", "enter \(wanted.wire)"])
        #expect(scene.server.windows.focusedWindow?.id == wanted.window.id)
        #expect(scene.redrawQueued(), "the workspace must show on a new frame")
    }

    /// An X client can ask for its window to be active at any time: it gets
    /// the keyboard on the workspace that shows and switches to no other.
    @Test func anXClientCannotSwitchWorkspacesByAskingToBeActive() throws {
        let scene = try FocusScene()
        let spaces = scene.server.spaces
        let first = try #require(spaces.activeSpace(forDisplay: FocusScene.output))
        let second = spaces.appendWorkspace(onOutput: FocusScene.output)
        let x11 = try scene.mapWindow(source: .xwayland)
        x11.window.currentOutputID = FocusScene.output
        let shown = try scene.mapWindow(on: first)
        scene.seatDriver.setKeyboardFocus(toSurfaceId: shown.surface)
        _ = scene.focusEvents()

        scene.runtime.xwaylandDriver.activateWindow(windowID: x11.window.id)
        #expect(scene.focusEvents() == ["leave \(shown.wire)", "enter \(x11.wire)"])

        #expect(spaces.assign(window: x11.window.id, toSpace: second))
        #expect(scene.focusEvents() == ["leave \(x11.wire)", "enter \(shown.wire)"])
        scene.runtime.xwaylandDriver.activateWindow(windowID: x11.window.id)
        #expect(scene.focusEvents().isEmpty)
        #expect(spaces.activeSpace(forDisplay: FocusScene.output) == first)

        // The user's own activation, from a taskbar, goes there.
        scene.runtime.windowDriver.foreignActivate(windowID: x11.window.id)
        #expect(spaces.activeSpace(forDisplay: FocusScene.output) == second)
        #expect(scene.focusEvents() == ["leave \(shown.wire)", "enter \(x11.wire)"])
    }

    /// The workspace keys act on the focused window's output, and with no
    /// window focused on the output they switched last, so the way back from
    /// an empty workspace is the same key press.
    @Test func workspaceKeysReturnFromAnEmptyWorkspace() throws {
        let scene = try FocusScene()
        let spaces = scene.server.spaces
        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        scene.server.applyDisplay(
            OutputState(id: 2, name: "Second", mode: mode, logicalX: 640, logicalY: 0))
        let keyboard = try #require(XkbKeyboard())
        let input = InputDispatch(xkb: keyboard, graph: scene.runtime)
        scene.graph.host.attach(input: input)
        let primary = spaces.activeSpace(forDisplay: FocusScene.output)
        let window = try scene.mapWindow(
            on: try #require(spaces.activeSpace(forDisplay: 2)), output: 2)
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)

        input.activateWorkspace(index: 2)
        #expect(window.window.spaceHidden)
        #expect(scene.server.windows.focusedWindow == nil)

        input.activateWorkspace(index: 1)
        #expect(!window.window.spaceHidden)
        #expect(scene.server.windows.focusedWindow?.id == window.window.id)
        #expect(spaces.activeSpace(forDisplay: FocusScene.output) == primary)
    }

    /// The seat loses its keyboard and regains it: the focused window keeps
    /// focus throughout, and the `wl_keyboard` its client binds when the
    /// capability returns enters it.
    @Test func aKeyboardBoundWhileItsWindowHasFocusEntersIt() throws {
        let scene = try FocusScene()
        let window = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)
        _ = scene.focusEvents()

        scene.runtime.seat.updateCapabilities(pointer: false, keyboard: false, touch: false)
        #expect(scene.focusEvents() == ["leave \(window.wire)"])
        #expect(scene.server.seatFocus.keyboardSurfaceID == UInt64(window.surface))

        scene.runtime.seat.updateCapabilities(pointer: false, keyboard: true, touch: false)
        let keyboard = scene.bindKeyboard()
        #expect(scene.focusEvents(keyboard: keyboard) == ["enter \(window.wire)"])
    }

    /// The session leaves its VT and returns: the key window stays key, and
    /// its client sees one leave and then one enter with a fresh serial.
    @Test func aSessionLeavingItsVTKeepsTheKeyWindow() throws {
        let scene = try FocusScene()
        let window = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)
        _ = scene.focusEvents()

        scene.seatDriver.sessionDeactivated()
        #expect(scene.focusEvents() == ["leave \(window.wire)"])
        #expect(scene.server.windows.focusedWindow?.id == window.window.id)

        scene.seatDriver.sessionActivated()
        #expect(scene.focusEvents() == ["enter \(window.wire)"])
    }

    /// The seat activates after a window took focus, as a session's first
    /// activation can: the window is entered again with the seat's serials.
    @Test func theSeatsFirstActivationReentersTheKeyWindow() throws {
        let scene = try FocusScene()
        let window = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)
        _ = scene.focusEvents()

        scene.seatDriver.sessionActivated()
        #expect(scene.focusEvents() == ["leave \(window.wire)", "enter \(window.wire)"])
        #expect(scene.server.seatFocus.keyboardSurfaceID == UInt64(window.surface))
    }

    /// A launcher on the overlay layer that asks for the keyboard for itself
    /// holds it while it is mapped: a window given focus meanwhile waits and
    /// takes it when the launcher leaves.
    @Test func aLayerSurfaceAskingExclusivelyHoldsTheKeyboardWhileItIsMapped() throws {
        let scene = try FocusScene()
        let first = try scene.mapWindow()
        let second = try scene.mapWindow()
        let launcher = try scene.mapWindow()
        launcher.window.source = .layerShell
        scene.seatDriver.setKeyboardFocus(toSurfaceId: first.surface)
        _ = scene.focusEvents()

        let record = LayerSurfaceRecord(
            id: UInt64(launcher.surface), layer: 3, anchor: 0, exclusiveZone: 0,
            margin: LayerMargin(top: 0, right: 0, bottom: 0, left: 0),
            outputID: FocusScene.output, namespace: "launcher", keyboardInteractivity: 1,
            mapped: true)
        scene.graph.windowManager.layerShellPolicy.register(record)
        scene.seatDriver.layerSurfacesChanged()
        #expect(scene.focusEvents() == ["leave \(first.wire)", "enter \(launcher.wire)"])

        // Focus given to a window waits beneath the launcher.
        scene.seatDriver.setKeyboardFocus(toSurfaceId: second.surface)
        #expect(scene.focusEvents().isEmpty)

        scene.graph.windowManager.layerShellPolicy.unregister(id: record.id)
        scene.seatDriver.layerSurfacesChanged()
        #expect(scene.focusEvents() == ["leave \(launcher.wire)", "enter \(second.wire)"])
    }

    /// The lock takes the keyboard from a launcher that holds it, and
    /// unlocking gives it back to the launcher.
    @Test func theLockTakesTheKeyboardFromALayerSurfaceAndReturnsIt() throws {
        let scene = try FocusScene()
        let launcher = try scene.mapWindow()
        launcher.window.source = .layerShell
        scene.graph.windowManager.layerShellPolicy.register(
            LayerSurfaceRecord(
                id: UInt64(launcher.surface), layer: 3, anchor: 0, exclusiveZone: 0,
                margin: LayerMargin(top: 0, right: 0, bottom: 0, left: 0),
                outputID: FocusScene.output, namespace: "launcher", keyboardInteractivity: 1,
                mapped: true))
        scene.seatDriver.layerSurfacesChanged()
        #expect(scene.focusEvents() == ["enter \(launcher.wire)"])

        _ = scene.graph.host.runtime.sessionLockDriver.sessionLockBegin()
        #expect(scene.focusEvents() == ["leave \(launcher.wire)"])
        scene.graph.host.runtime.sessionLockDriver.sessionLockEnd()
        #expect(scene.focusEvents() == ["enter \(launcher.wire)"])
    }

    /// A lock's first surface takes the keyboard; when it shows no longer
    /// the lock's other surface takes it; unlocking removes the lock's
    /// windows and returns the keyboard to the window that held it.
    @Test func aLockSurfaceHoldsTheKeyboardUntilTheSessionUnlocks() throws {
        let scene = try FocusScene()
        let window = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)
        _ = scene.focusEvents()
        let lock = scene.runtime.sessionLockDriver
        _ = lock.sessionLockBegin()
        #expect(scene.focusEvents() == ["leave \(window.wire)"])

        let first = try scene.mapLockSurface()
        let second = try scene.mapLockSurface()
        #expect(scene.focusEvents() == ["enter \(first.wire)"])

        lock.sessionLockSurfaceUnmapped(surfaceID: first.surface)
        #expect(scene.focusEvents() == ["leave \(first.wire)", "enter \(second.wire)"])
        #expect(scene.server.windows.window(bySurfaceObjectId: first.surface) == nil)

        lock.sessionLockEnd()
        #expect(scene.focusEvents() == ["leave \(second.wire)", "enter \(window.wire)"])
        #expect(!scene.server.windows.windows.contains { $0.source == .lock })
    }

    @Test func unlockingReturnsFocusToTheWindowThatHeldIt() throws {
        let scene = try FocusScene()
        let window = try scene.mapWindow()
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)
        _ = scene.focusEvents()

        _ = scene.graph.host.runtime.sessionLockDriver.sessionLockBegin()
        #expect(scene.focusEvents() == ["leave \(window.wire)"])
        // While locked an application window cannot take focus.
        scene.seatDriver.setKeyboardFocus(toSurfaceId: window.surface)
        #expect(scene.focusEvents().isEmpty)

        scene.graph.host.runtime.sessionLockDriver.sessionLockEnd()
        #expect(scene.focusEvents() == ["enter \(window.wire)"])
        #expect(scene.server.windows.focusedWindow?.id == window.window.id)
    }
}
