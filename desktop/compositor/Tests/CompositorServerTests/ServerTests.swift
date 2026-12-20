import CompositorServerTypes
import Testing

@testable import CompositorServer

@MainActor
@Test func desktopLayoutPlacesOutputsWithoutOverlapAndNormalizesPrimary() {
    let layout = DesktopLayout()
    var mode = DisplayMode()
    mode.pixelWidth = 1_920
    mode.pixelHeight = 1_080
    mode.refreshMhz = 60_000

    let first = layout.addDisplay(
        OutputState(id: 10, name: "DP-1", mode: mode, logicalX: 50, logicalY: 25))
    let placement = layout.automaticPlacement()
    let second = layout.addDisplay(
        OutputState(
            id: 20, name: "DP-2", mode: mode, logicalX: placement.x, logicalY: placement.y))

    #expect(second.logicalRect.x == first.logicalRect.maxX)
    #expect(second.logicalRect.y == first.logicalRect.y)
    #expect(layout.primaryDisplayID() == 10)
    _ = layout.removeDisplay(id: 10)
    #expect(layout.primaryDisplayID() == 20)
}

@MainActor
@Test func displayAndWindowABIRoundTrip() throws {
    let server = NucleusCompositorServer()
    server.serverReset()

    var mode = WireDisplayMode()
    mode.pixelWidth = 3000
    mode.pixelHeight = 2000
    mode.refreshMhz = 120000

    server.applyDisplay(
        OutputState(
            id: 7, name: "Test", mode: mode, logicalX: 10, logicalY: 20, fractionalScale: 2),
        primary: true)

    let rect = try server.displayFind(id: 7)
    #expect(rect.x == 10)
    #expect(rect.y == 20)
    #expect(rect.width == 1500)
    #expect(rect.height == 1000)
    let desktopBounds = try server.displayDesktopBounds()
    #expect(desktopBounds.x == rect.x)
    #expect(desktopBounds.y == rect.y)
    #expect(desktopBounds.width == rect.width)
    #expect(desktopBounds.height == rect.height)
    #expect(server.displayOutputForPoint(x: 20, y: 30) == 7)
    #expect(server.displayOutputForPoint(x: -100, y: -100) == 0)
    #expect(server.displayFractionalScaleAt(x: 20, y: 30) == 2)
    #expect(server.displayFractionalScaleForOutput(id: 7) == 2)
    #expect(server.displayFractionalScaleForOutput(id: 99) == 0)
    #expect(server.spacesActiveForDisplay(displayID: 7) != 0)
    #expect(try server.spacesOverlayDisplayID() == 7)

    let windowID = try server.windowCreate(source: .xdg)
    #expect(windowID != 0)

    var windowRect = WireWindowRect()
    windowRect.x = 30
    windowRect.y = 40
    windowRect.width = 800
    windowRect.height = 600
    try server.windowSetGeometry(id: windowID, rect: windowRect)
    let queriedRect = try server.windowGetGeometry(id: windowID)
    #expect(queriedRect.x == 30)
    #expect(queriedRect.y == 40)
    #expect(queriedRect.width == 800)
    #expect(queriedRect.height == 600)

    guard let window = server.window(id: windowID) else {
        Issue.record("missing created window")
        return
    }
    window.protocolState.queueConfigure(
        WindowPendingConfigure(
            serial: 44,
            rect: WindowRect(x: 30, y: 40, width: 800, height: 600),
            activeMaximized: false,
            activeFullscreen: false,
            resizing: false,
            specialOutputID: nil))
    #expect(server.windowPendingConfigureCount(id: windowID) == 1)
    #expect(window.protocolState.latest?.serial == 44)
    #expect(window.protocolState.configure(forAckSerial: 44)?.rect.width == 800)
    #expect(window.consumeAckedConfigure(serial: 44) != nil)
    #expect(server.windowPendingConfigureCount(id: windowID) == 0)

    window.mapped = true
    window.currentOutputID = 7
    window.requestedFullscreen = true
    window.specialOutputID = 7
    window.level = 100
    window.restoreRect = WindowRect(x: 45, y: 55, width: 640, height: 480)
    window.tileEdges = TileEdges(left: true, top: true)
    #expect(server.windowGetRequestedFullscreen(id: windowID))
    #expect(server.windowGetCurrentOutput(id: windowID) == 7)
    #expect(server.windowGetLevel(id: windowID) == 100)
    let queriedEdges = try server.windowGetTileEdges(id: windowID)
    #expect(queriedEdges.left == true)
    #expect(queriedEdges.top == true)
    let policySnapshot = try server.windowCopyPolicySnapshot(windowID: windowID)
    #expect(policySnapshot.policyOutputId == 7)
    #expect(policySnapshot.requestedFullscreenOutputId == 7)
    #expect(policySnapshot.requestedSpecial.activeFullscreen == true)
    #expect(policySnapshot.requestedSpecial.willSpecial == true)
    #expect(policySnapshot.managedAppWindow == true)
    var usable = WireUsableArea()
    usable.x = 10
    usable.y = 20
    usable.w = 1200
    usable.h = 900
    let layoutSnapshot = try server.spacesOutputLayoutSnapshot(outputID: 7, usable: usable)
    let fullscreenRect = layoutSnapshot.fullscreenRect
    #expect(fullscreenRect.x == 10)
    #expect(fullscreenRect.y == 20)
    #expect(fullscreenRect.width == 1500)
    #expect(fullscreenRect.height == 1000)
    let maximizedRect = layoutSnapshot.maximizedRect
    #expect(maximizedRect.x == 20)
    #expect(maximizedRect.y == 40)
    #expect(maximizedRect.width == 1200)
    #expect(maximizedRect.height == 900)
    let defaultRect = layoutSnapshot.defaultRect
    #expect(defaultRect.x == 220)
    #expect(defaultRect.y == 190)
    #expect(defaultRect.width == 800)
    #expect(defaultRect.height == 600)

    let secondWindowID = try server.windowCreate(source: .xwayland)
    #expect(secondWindowID != 0)
    #expect(server.windowListRaise(id: windowID))

    let iterated = [WireWindowRenderOrderEntry](
        capacity: Int(server.windowRenderOrderCount(frontToBack: false))
    ) { out in
        server.windowRenderOrderFill(frontToBack: false, into: &out)
    }
    #expect(iterated.map(\.windowId) == [secondWindowID, windowID])

    let frontIterated = [WireWindowRenderOrderEntry](
        capacity: Int(server.windowRenderOrderCount(frontToBack: true))
    ) { out in
        server.windowRenderOrderFill(frontToBack: true, into: &out)
    }
    #expect(frontIterated.map(\.windowId) == [windowID, secondWindowID])

    let spaceID = try server.spacesCreate(outputID: 7)
    #expect(spaceID != 0)
    #expect(server.spacesAssignWindowToSpace(windowID: windowID, spaceID: spaceID))

    try server.windowDestroy(id: windowID)
    try server.windowDestroy(id: secondWindowID)
}

@MainActor
@Test func zeroOutputSuspensionKeepsNonOutputStateAndRejectsOutputCalls() throws {
    let server = NucleusCompositorServer()
    #expect(server.outputAvailability == .suspendedNoOutputs)
    #expect(server.spaces.overlayDisplayID(layout: server.layout) == nil)

    #expect(throws: HostCallError.noOutputs) {
        try server.displayPrimaryID()
    }
    #expect(throws: HostCallError.noOutputs) {
        try server.displayDesktopBounds()
    }
    #expect(throws: HostCallError.noOutputs) {
        try server.spacesOverlayDisplayID()
    }
    #expect(throws: HostCallError.noOutputs) {
        try server.spacesCreate(outputID: 41)
    }

    let retainedWindowID = try server.windowCreate(source: .xdg)
    #expect(server.window(id: retainedWindowID) != nil)

    var mode = WireDisplayMode()
    mode.pixelWidth = 1_920
    mode.pixelHeight = 1_080
    mode.refreshMhz = 60_000

    server.applyDisplay(OutputState(id: 11, name: "Test", mode: mode), primary: true)
    #expect(server.transitionOutputAvailability(to: .available))
    #expect(!server.transitionOutputAvailability(to: .available))
    #expect(try server.displayPrimaryID() == 11)
    #expect(try server.spacesOverlayDisplayID() == 11)

    server.removeDisplay(11)
    #expect(server.transitionOutputAvailability(to: .suspendedNoOutputs))
    #expect(server.window(id: retainedWindowID) != nil)
    #expect(throws: HostCallError.noOutputs) {
        try server.displayFind(id: 11)
    }

    server.applyDisplay(OutputState(id: 29, name: "Test", mode: mode), primary: true)
    #expect(server.transitionOutputAvailability(to: .available))
    #expect(try server.displayPrimaryID() == 29)
    #expect(try server.spacesOverlayDisplayID() == 29)
    #expect(server.layout.display(id: 11) == nil)
    #expect(server.window(id: retainedWindowID) != nil)

    server.applyDisplay(OutputState(id: 37, name: "Test", mode: mode), primary: true)
    #expect(server.layout.displays.map(\.id).sorted() == [29, 37])
    server.removeDisplay(29)
    #expect(server.outputAvailability == .available)
    #expect(try server.displayPrimaryID() == 37)
    server.removeDisplay(37)
    #expect(server.transitionOutputAvailability(to: .suspendedNoOutputs))
    #expect(!server.transitionOutputAvailability(to: .suspendedNoOutputs))
}

@MainActor
@Test func spacesHideWindowsOnInactiveWorkspace() throws {
    let server = NucleusCompositorServer()
    server.serverReset()

    var mode = WireDisplayMode()
    mode.pixelWidth = 1920
    mode.pixelHeight = 1080
    mode.refreshMhz = 60000
    server.applyDisplay(OutputState(id: 1, name: "Test", mode: mode), primary: true)

    // The output gets an auto-created active workspace.
    let active = server.spacesActiveForDisplay(displayID: 1)
    #expect(active != 0)

    // A mapped managed window (output set before map) joins the output's active
    // workspace and is therefore visible, not space-hidden.
    let window = server.createWindow(source: .xdg)
    let windowID = window.id
    window.currentOutputID = 1
    window.mapped = true
    #expect(server.windowGetSpaceHidden(id: windowID) == false)

    // A second workspace on the same output; switching to it hides the window
    // (it stays on the now-inactive first workspace).
    let second = try server.spacesCreate(outputID: 1)
    #expect(server.spacesSetActive(displayID: 1, spaceID: second))
    #expect(server.spacesActiveForDisplay(displayID: 1) == second)
    #expect(server.windowGetSpaceHidden(id: windowID) == true)

    // Switching back reveals it again.
    #expect(server.spacesSetActive(displayID: 1, spaceID: active))
    #expect(server.windowGetSpaceHidden(id: windowID) == false)

    // Moving the window to the (now inactive) second workspace hides it without
    // switching the active workspace.
    #expect(server.spacesAssignWindowToSpace(windowID: windowID, spaceID: second))
    #expect(server.spacesActiveForDisplay(displayID: 1) == active)
    #expect(server.windowGetSpaceHidden(id: windowID) == true)

    // Activating an unknown / wrong-output workspace is refused and changes nothing.
    #expect(server.spacesSetActive(displayID: 1, spaceID: 9999) == false)
    #expect(server.spacesActiveForDisplay(displayID: 1) == active)

    try server.windowDestroy(id: windowID)
}

@MainActor
@Test func spaceHiddenMirrorDrivesSceneVisibility() throws {
    // The scene feeder (visibleInScene) and hit-test (eligibleForInput) read the
    // per-window `spaceHidden` mirror, which the server must keep in sync with the
    // authoritative Spaces.isSpaceHidden on every workspace change — otherwise the
    // mirror stays permanently false and windows are never hidden by workspace.
    let server = NucleusCompositorServer()
    server.serverReset()

    var mode = WireDisplayMode()
    mode.pixelWidth = 1920
    mode.pixelHeight = 1080
    mode.refreshMhz = 60000
    server.applyDisplay(OutputState(id: 1, name: "Test", mode: mode), primary: true)

    let active = server.spacesActiveForDisplay(displayID: 1)
    let window = server.createWindow(source: .xdg)
    let windowID = window.id
    window.currentOutputID = 1
    window.mapped = true

    // Visible on its active workspace: mirror false, scene + input eligible.
    #expect(window.spaceHidden == false)
    #expect(window.visibleInScene())
    #expect(window.eligibleForInput())

    // Switching to a second workspace hides the window from scene AND input.
    let second = try server.spacesCreate(outputID: 1)
    #expect(server.spacesSetActive(displayID: 1, spaceID: second))
    #expect(window.spaceHidden == true)
    #expect(!window.visibleInScene())
    #expect(!window.eligibleForInput())

    // Switching back reveals it.
    #expect(server.spacesSetActive(displayID: 1, spaceID: active))
    #expect(window.spaceHidden == false)
    #expect(window.visibleInScene())

    try server.windowDestroy(id: windowID)
}

/// Two outputs side by side, each 1920×1080 with its own workspaces.
@MainActor
private func serverWithTwoOutputs() -> NucleusCompositorServer {
    let server = NucleusCompositorServer()
    var mode = WireDisplayMode()
    mode.pixelWidth = 1920
    mode.pixelHeight = 1080
    mode.refreshMhz = 60000
    server.applyDisplay(OutputState(id: 1, name: "Left", mode: mode), primary: true)
    server.applyDisplay(OutputState(id: 2, name: "Right", mode: mode, logicalX: 1920, logicalY: 0))
    return server
}

@MainActor
@Test func anApplicationWindowIsOnAWorkspaceOfItsOutputWhileItIsMapped() throws {
    let server = serverWithTwoOutputs()
    let window = server.createWindow(source: .xdg)
    let left = server.spaces.activeSpace(forDisplay: 1)
    let right = server.spaces.activeSpace(forDisplay: 2)

    // It joins once it is mapped and on an output, whichever comes last.
    window.mapped = true
    #expect(server.spaces.assignedSpace(forWindow: window.id) == nil)
    window.currentOutputID = 1
    #expect(server.spaces.assignedSpace(forWindow: window.id) == left)

    window.currentOutputID = 2
    #expect(server.spaces.assignedSpace(forWindow: window.id) == right)

    // A window moved to another workspace of its output stays there.
    let second = server.spaces.appendWorkspace(onOutput: 2)
    #expect(server.spaces.assign(window: window.id, toSpace: second))
    #expect(window.spaceHidden)
    #expect(!server.spaces.removeSpace(second), "a workspace with a window stays")

    // Unmapping leaves the workspace, and mapping again joins the one shown.
    window.mapped = false
    #expect(server.spaces.assignedSpace(forWindow: window.id) == nil)
    #expect(!window.spaceHidden)
    window.mapped = true
    #expect(server.spaces.assignedSpace(forWindow: window.id) == right)

    // A window that turns out not to be an application's leaves too.
    window.managedAppWindow = false
    #expect(server.spaces.assignedSpace(forWindow: window.id) == nil)
}

@MainActor
@Test func aClosedWindowLeavesItsWorkspaceEmpty() throws {
    let server = serverWithTwoOutputs()
    let window = server.createWindow(source: .xdg)
    window.currentOutputID = 1
    window.mapped = true
    let second = server.spaces.appendWorkspace(onOutput: 1)
    #expect(server.spaces.assign(window: window.id, toSpace: second))

    #expect(server.destroyWindow(id: window.id))

    #expect(server.spaces.windowIDs(inSpace: second).isEmpty)
    #expect(server.spaces.removeSpace(second))
}

/// A window on a workspace that does not show, whose output goes away, is
/// visible on the output it goes to, or on the next one when none is left.
@MainActor
@Test func aHiddenWindowShowsWhenItsOutputGoesAway() {
    let server = serverWithTwoOutputs()
    let window = server.createWindow(source: .xdg)
    window.currentOutputID = 2
    window.mapped = true
    let second = server.spaces.appendWorkspace(onOutput: 2)
    #expect(server.spaces.assign(window: window.id, toSpace: second))
    #expect(window.spaceHidden)

    window.currentOutputID = 1
    server.removeDisplay(2)
    #expect(!window.spaceHidden)
    #expect(
        server.spaces.assignedSpace(forWindow: window.id)
            == server.spaces.activeSpace(forDisplay: 1))

    window.currentOutputID = nil
    server.removeDisplay(1)
    #expect(server.spaces.assignedSpace(forWindow: window.id) == nil)
    #expect(!window.spaceHidden)

    server.applyDisplay(OutputState(id: 3, name: "Next", mode: WireDisplayMode()), primary: true)
    window.currentOutputID = 3
    #expect(
        server.spaces.assignedSpace(forWindow: window.id)
            == server.spaces.activeSpace(forDisplay: 3))
}

@MainActor
@Test func spacesEnsureCreatesWorkspacesOnDemand() throws {
    let server = NucleusCompositorServer()
    server.serverReset()

    var mode = WireDisplayMode()
    mode.pixelWidth = 1920
    mode.pixelHeight = 1080
    mode.refreshMhz = 60000
    server.applyDisplay(OutputState(id: 1, name: "Test", mode: mode), primary: true)

    // The output starts with its auto-created workspace 1.
    let first = server.spacesActiveForDisplay(displayID: 1)
    #expect(first != 0)
    // Ensuring index 1 returns that same workspace — idempotent, no new space.
    #expect(server.spacesEnsureForOutput(outputID: 1, index: 1) == first)
    // Ensuring index 3 creates the missing leading workspaces and returns the
    // third; re-asking the same index is stable.
    let third = server.spacesEnsureForOutput(outputID: 1, index: 3)
    #expect(third != 0)
    #expect(third != first)
    #expect(server.spacesEnsureForOutput(outputID: 1, index: 3) == third)
    // The intermediate workspace (index 2) was created and is distinct.
    let second = server.spacesEnsureForOutput(outputID: 1, index: 2)
    #expect(second != first)
    #expect(second != third)
    // Index 0 is invalid.
    #expect(server.spacesEnsureForOutput(outputID: 1, index: 0) == 0)
    // The Super+N switch path activates a created workspace.
    #expect(server.spacesSetActive(displayID: 1, spaceID: third))
    #expect(server.spacesActiveForDisplay(displayID: 1) == third)
}

@MainActor
final class RecordingSelectionObserver: DataSelectionObserver {
    var changes: [(kind: SelectionKind, seat: UInt64)] = []
    func selectionDidChange(kind: SelectionKind, seat: DataSeatHandle) {
        changes.append((kind, seat.rawValue))
    }
}

@MainActor
@Test func dataExchangeSharedPrimitivesBackDataControl() {
    // The ext_data_control projection stands on three shared DataExchangeService
    // primitives: a process-unique handle space (so its handles never collide with
    // wl_data_device's in the shared maps), a source-event registry (so a transfer
    // or cancel crosses to the owning source's router), and a selection-change
    // broadcast (so the always-on clipboard view stays current). This pins them.
    let service = NucleusCompositorServer().dataExchange
    service.reset()

    // Handles are unique and non-zero.
    let h1 = service.allocateHandle()
    let h2 = service.allocateHandle()
    #expect(h1 != 0 && h2 != 0 && h1 != h2)

    let observer = RecordingSelectionObserver()
    service.addSelectionObserver(observer)

    let seat = DataSeatHandle(rawValue: 1)
    let client = DataClientHandle(rawValue: 7)

    // A source with a registered send/cancel emitter (models a router's source).
    let src = DataSourceHandle(rawValue: service.allocateHandle())
    service.sourceCreated(src, ownerKind: .wayland, client: client)
    service.addMimeType("text/plain", to: src)
    service.addMimeType("text/html", to: src)
    var sentMimes: [String] = []
    var cancelledCount = 0
    service.registerSourceEvents(
        src, onSend: { mime, _ in sentMimes.append(mime) }, onCancel: { cancelledCount += 1 })

    // The mime accessor reflects offer order (the projection enumerates offers with it).
    #expect(service.mimeTypes(for: src) == ["text/plain", "text/html"])

    // Setting the clipboard selection fires the broadcast.
    _ = service.setSelection(kind: .clipboard, seat: seat, source: src, serial: 1)
    #expect(observer.changes.contains { $0.kind == .clipboard && $0.seat == 1 })

    // A transfer routes through the registered emitter — models a paste reaching
    // the owning source regardless of which router holds the offer.
    let offer = DataOfferHandle(rawValue: service.allocateHandle())
    service.offerCreated(offer, kind: .clipboard, source: src, destination: client)
    let transfer = service.requestTransfer(offer, mimeType: "text/plain")
    #expect(transfer.allowed)
    if let s = transfer.source { service.emitSourceSend(s, mimeType: "text/plain", fd: -1) }
    #expect(sentMimes == ["text/plain"])

    // The cancel emitter reaches the owning source.
    service.emitSourceCancelled(src)
    #expect(cancelledCount == 1)

    // Replacing the selection fires the broadcast again and reports the superseded
    // owner so the projection can cancel it.
    let before = observer.changes.count
    let src2 = DataSourceHandle(rawValue: service.allocateHandle())
    service.sourceCreated(src2, ownerKind: .wayland, client: client)
    let plan = service.setSelection(kind: .clipboard, seat: seat, source: src2, serial: 2)
    #expect(observer.changes.count > before)
    #expect(plan.cancelSource == src)

    // Destroying the owning source clears the selection and fires the broadcast.
    let beforeDestroy = observer.changes.count
    _ = service.sourceDestroyed(src2)
    #expect(observer.changes.count > beforeDestroy)
    #expect(service.snapshot(seat: seat).clipboardOwner == nil)

    service.removeSelectionObserver(observer)
    service.reset()
}

@MainActor
@Test func eventDispatchAdvancesState() throws {
    let server = NucleusCompositorServer()
    server.serverReset()

    var event = WireEventRecord()
    event.kind = .mouseMoved
    event.x = 12
    event.y = 34
    var bounds = WirePointerBounds()
    bounds.minX = 0
    bounds.minY = 0
    bounds.maxX = 100
    bounds.maxY = 100
    let decision = try server.eventServerDispatch(event: event, bounds: bounds)
    #expect(decision.action == .route)
    #expect(decision.event.x == 12)
    #expect(decision.event.y == 34)
    #expect(decision.state.cursorX == 12)
    #expect(decision.state.cursorY == 34)
    #expect(decision.change.cursorMoved == true)
}

@MainActor
@Test func seatFocusABIRoundTrip() throws {
    let server = NucleusCompositorServer()
    server.serverReset()

    server.seatFocusSetPointer(surfaceID: 0x111)
    server.seatFocusSetKeyboard(surfaceID: 0x222)
    server.seatFocusRecordPointerButton(state: 1, serial: 44, focusedSurfaceID: 0x111)

    var snapshot = try server.seatFocusGetSnapshot()
    #expect(snapshot.pointerSurfaceId == 0x111)
    #expect(snapshot.keyboardSurfaceId == 0x222)
    #expect(snapshot.buttonCount == 1)
    #expect(snapshot.lastPointerButtonSerial == 44)
    #expect(snapshot.lastPointerButtonSurfaceId == 0x111)

    server.seatFocusInvalidateSurface(surfaceID: 0x111)
    snapshot = try server.seatFocusGetSnapshot()
    #expect(snapshot.pointerSurfaceId == 0)
    #expect(snapshot.keyboardSurfaceId == 0x222)
    #expect(snapshot.buttonCount == 0)
    #expect(snapshot.lastPointerButtonSerial == 0)

    server.seatFocusClearKeyboard()
    snapshot = try server.seatFocusGetSnapshot()
    #expect(snapshot.keyboardSurfaceId == 0)
}

@MainActor
@Test func raiseKeepsChildWindowsAboveTheirParent() {
    let list = WindowList()
    let parent = Window(id: 1, source: .xdg)
    let child = Window(id: 2, source: .xdg)
    child.parentWindowID = 1
    let other = Window(id: 3, source: .xdg)
    list.add(parent)
    list.add(child)
    list.add(other)
    // orderedIDs is back-to-front; the last id is frontmost.
    #expect(list.orderedIDs() == [1, 2, 3])

    // Raising the parent brings its child along, above the parent — a dialog
    // is never buried under the window it belongs to.
    list.raise(id: 1)
    #expect(list.orderedIDs() == [3, 1, 2])

    // Raising an unrelated window keeps the child directly above its parent.
    list.raise(id: 3)
    #expect(list.orderedIDs() == [1, 2, 3])

    // Raising the child brings the whole family forward, child still above parent.
    list.raise(id: 2)
    #expect(list.orderedIDs() == [3, 1, 2])
}

@MainActor
@Test func fullscreenOcclusionPredicate() throws {
    let server = NucleusCompositorServer()
    server.serverReset()

    var mode = WireDisplayMode()
    mode.pixelWidth = 1920
    mode.pixelHeight = 1080
    mode.refreshMhz = 60000
    server.applyDisplay(
        OutputState(id: 1, name: "Test", mode: mode, logicalX: 0, logicalY: 0), primary: true)

    // Created back-to-front: `back` (farthest back), the fullscreen `owner`, then
    // `front` (front-most). Same level, so insertion order is the z-order.
    let back = server.createWindow(source: .xdg)
    let owner = server.createWindow(source: .xdg)
    let front = server.createWindow(source: .xdg)
    for window in [back, owner, front] {
        window.mapped = true
        window.currentOutputID = 1
    }
    owner.specialOutputID = 1
    owner.activeFullscreen = true

    // The front-most fullscreen window is the owner.
    #expect(server.fullscreenOwner(onOutput: 1)?.id == owner.id)

    // Same level: behind the owner is occluded, in front is not, and the owner
    // does not occlude itself.
    #expect(server.isOccludedByFullscreen(back))
    #expect(!server.isOccludedByFullscreen(front))
    #expect(!server.isOccludedByFullscreen(owner))

    // Cross-level: a higher level is never occluded by a lower-level fullscreen
    // owner (even from behind in raw order); a lower level always is.
    front.level = 10
    #expect(!server.isOccludedByFullscreen(front))
    back.level = -10
    #expect(server.isOccludedByFullscreen(back))

    // Shell panels on the output are covered in every layer below the
    // overlay, though they stack above application windows; the overlay
    // stays above the fullscreen window.
    let panel = server.createWindow(source: .layerShell)
    panel.managedAppWindow = false
    panel.mapped = true
    panel.currentOutputID = 1
    panel.level = 100
    #expect(server.isOccludedByFullscreen(panel))
    #expect(server.fullscreenOccludedWindowIDs().contains(panel.id))
    panel.level = Window.layerShellOverlayLevel
    #expect(!server.isOccludedByFullscreen(panel))

    // A fullscreen window on a workspace that does not show covers nothing on
    // the one that does.
    panel.level = 100
    let second = server.spaces.appendWorkspace(onOutput: 1)
    #expect(server.spaces.assign(window: owner.id, toSpace: second))
    #expect(server.fullscreenOwner(onOutput: 1) == nil)
    #expect(server.fullscreenOccludedWindowIDs().isEmpty)
    #expect(server.spaces.setActiveSpace(second, forDisplay: 1))
    #expect(server.fullscreenOwner(onOutput: 1)?.id == owner.id)
    #expect(server.isOccludedByFullscreen(panel))

    // A minimized fullscreen window is not an owner; nothing is occluded.
    owner.minimized = true
    #expect(server.fullscreenOwner(onOutput: 1) == nil)
    #expect(!server.isOccludedByFullscreen(back))
}

// MARK: - The window's frame

@MainActor
@Test func aFrameChangeCarriesItsMotionToTheSceneOnce() {
    let window = Window(id: 1, source: .xdg)
    window.setFrame(WindowRect(x: 0, y: 0, width: 400, height: 300))
    #expect(window.takeFrameMotion() == .immediate)
    #expect(window.takeFrameMotion() == nil)

    // An animated change stays animated through later followed changes, so a
    // client resizing during a tile does not cut the motion.
    window.setFrame(WindowRect(x: 200, y: 0, width: 400, height: 300), motion: .animated)
    window.setFrame(WindowRect(x: 200, y: 0, width: 420, height: 300), motion: .follow)
    #expect(window.takeFrameMotion() == .animated)

    // An immediate change ends it.
    window.setFrame(WindowRect(x: 0, y: 0, width: 400, height: 300), motion: .animated)
    window.setFrame(WindowRect(x: 10, y: 0, width: 400, height: 300))
    #expect(window.takeFrameMotion() == .immediate)

    // Setting the frame it has changes nothing.
    window.setFrame(WindowRect(x: 10, y: 0, width: 400, height: 300), motion: .animated)
    #expect(window.takeFrameMotion() == nil)
}

@MainActor
@Test func theFrameAndTheClientsContentExtentStayIndependent() {
    let window = Window(id: 42, source: .xdg)
    window.committedLogicalSize = RenderSize(w: 600, h: 440)
    window.setFrame(WindowRect(x: 30, y: 40, width: 1000, height: 700))
    #expect(window.frame == WindowRect(x: 30, y: 40, width: 1000, height: 700))
    #expect(
        window.committedLogicalSize == RenderSize(w: 600, h: 440),
        "a frame change must not overwrite the client's content extent")
}

@Test func configureAcknowledgementsConsumeOnlyTheIssuedPrefixAcrossWrap() {
    var state = WindowProtocolState()
    for serial: UInt32 in [.max, 0, 2] {
        state.queueConfigure(
            WindowPendingConfigure(
                serial: serial, rect: WindowRect(),
                activeMaximized: false, activeFullscreen: false, resizing: false,
                specialOutputID: nil))
    }
    #expect(state.configure(forAckSerial: .max)?.serial == .max)
    #expect(state.consumeAcked(.max)?.serial == .max)
    #expect(state.consumeAcked(.max) == nil)
    #expect(state.consumeAcked(1) == nil)
    #expect(state.consumeAcked(0)?.serial == 0)
    #expect(state.pendingConfigures.map(\.serial) == [2])
}
