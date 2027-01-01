import CompositorServerTypes
import Testing

@testable import CompositorServer
@testable import CompositorWindowManager

@MainActor
@Suite(.serialized)
struct WindowManagerBehaviorTests {
    private let server: BitmeadowCompositorServer
    private let windowManager: WindowManager

    init() {
        let server = BitmeadowCompositorServer()
        self.server = server
        self.windowManager = WindowManager(server: server)
    }

    @MainActor
    private func seedConfigurePolicyDisplay(id: UInt64 = 7, x: Double = 0) throws {
        var mode = WireDisplayMode()
        mode.pixelWidth = 1600
        mode.pixelHeight = 900
        mode.refreshMhz = 60000
        server.applyDisplay(
            OutputState(id: id, name: "Test", mode: mode, logicalX: x), primary: id == 7)
    }

    private func layerSurfaceRecord(
        id: UInt64,
        outputID: UInt64,
        anchor: UInt32,
        exclusiveZone: Int32,
        marginTop: Int32 = 0,
        marginRight: Int32 = 0,
        marginBottom: Int32 = 0,
        marginLeft: Int32 = 0,
        mapped: Bool = true
    ) -> LayerSurfaceRecord {
        LayerSurfaceRecord(
            id: id,
            layer: 2,
            anchor: anchor,
            exclusiveZone: exclusiveZone,
            margin: LayerMargin(
                top: marginTop, right: marginRight, bottom: marginBottom, left: marginLeft),
            outputID: outputID,
            namespace: "",
            keyboardInteractivity: 1,
            mapped: mapped
        )
    }

    @MainActor
    private func bitmeadow_compositor_window_manager_record_configure_sent(
        _ windowID: UInt64,
        _ serial: UInt32,
        _ plan: ConfigurePlan
    ) -> WindowPendingConfigure? {
        windowManager.recordConfigureSent(windowID: windowID, serial: serial, plan: plan)
    }

    @MainActor
    private func bitmeadow_compositor_window_manager_report_configure_ack(
        _ windowID: UInt64,
        _ ackedSerial: UInt32
    ) -> WindowPendingConfigure? {
        windowManager.reportConfigureAck(windowID: windowID, ackedSerial: ackedSerial)
    }

    @MainActor
    private func bitmeadow_compositor_window_manager_normalize_output_state(
        _ windowID: UInt64,
        _ fallbackOutputID: UInt64,
        _ hasTranslatedRestore: UInt8,
        _ translatedRestore: WireWindowRect,
        _ translatedRestoreOutputID: UInt64
    ) -> UInt8 {
        let restore =
            hasTranslatedRestore != 0
            ? RestoreTranslation(
                rect: WindowRect(wireValue: translatedRestore), outputID: translatedRestoreOutputID)
            : nil
        return windowManager.normalizeOutputState(
            windowID: windowID,
            fallbackOutputID: fallbackOutputID,
            translatedRestore: restore
        ) ? 1 : 0
    }

    @MainActor
    @unsafe private func bitmeadow_compositor_window_manager_migrate_off_output(
        _ windowID: UInt64,
        _ removedOutputID: UInt64,
        _ hasFallbackOutputID: UInt8,
        _ fallbackOutputID: UInt64,
        _ hasRemovedUsable: UInt8,
        _ removedUsable: WireUsableArea,
        _ hasFallbackUsable: UInt8,
        _ fallbackUsable: WireUsableArea,
        _ hasFullscreenRect: UInt8,
        _ fullscreenRect: WireWindowRect,
        _ hasMaximizedRect: UInt8,
        _ maximizedRect: WireWindowRect,
        _ outManaged: UnsafeMutablePointer<UInt8>?,
        _ outChanged: UnsafeMutablePointer<UInt8>?,
        _ outSpecialChanged: UnsafeMutablePointer<UInt8>?
    ) -> UInt8 {
        guard
            let result = try? windowManager.migrateOffOutput(
                windowID: windowID,
                removedOutputID: removedOutputID,
                hasFallbackOutputID: hasFallbackOutputID != 0,
                fallbackOutputID: fallbackOutputID,
                hasRemovedUsable: hasRemovedUsable != 0,
                removedUsable: removedUsable,
                hasFallbackUsable: hasFallbackUsable != 0,
                fallbackUsable: fallbackUsable,
                hasFullscreenRect: hasFullscreenRect != 0,
                fullscreenRect: fullscreenRect,
                hasMaximizedRect: hasMaximizedRect != 0,
                maximizedRect: maximizedRect
            )
        else { return 0 }
        unsafe outManaged?.pointee = result.managed ? 1 : 0
        unsafe outChanged?.pointee = result.changed ? 1 : 0
        unsafe outSpecialChanged?.pointee = result.specialChanged ? 1 : 0
        return 1
    }

    @MainActor
    @Test func outputlessPlacementSuspendsWithoutDiscardingTheWindow() throws {
        server.serverReset()
        windowManager.reset()
        let windowID = try server.windowCreate(source: .xdg)

        #expect(
            windowManager.planConfigure(
                ConfigureRequest(windowID: windowID, reason: .initialMap)) == nil)
        #expect(server.window(id: windowID) != nil)

        let centered = try #require(
            windowManager.centeredFirstMapRect(
                windowID: windowID,
                contentWidth: 640,
                contentHeight: 480))
        #expect(
            centered
                == WindowRect(
                    x: 0, y: 0, width: 640, height: 480))
    }

    @MainActor
    @Test func interactionStateHostMethodsRoundTrip() throws {
        windowManager.reset()

        var rect = WireWindowRect()
        rect.x = 10
        rect.y = 20
        rect.width = 100
        rect.height = 80
        windowManager.seedInteractiveStartContext(
            windowID: 77, cursorX: 5, cursorY: 5, startRect: rect)
        windowManager.beginInteractiveMove(windowID: 77, serial: 44)
        #expect(windowManager.interactiveGrabActive() == true)

        let moveUpdate = try #require(
            windowManager.updateInteractiveGrab(cursorX: 15, cursorY: 25))
        #expect(moveUpdate.mode == .move)
        #expect(moveUpdate.windowId == 77)
        #expect(moveUpdate.rect.x == 20)
        #expect(moveUpdate.rect.y == 40)
        #expect(moveUpdate.rect.width == 100)
        #expect(moveUpdate.needsResizeConfigure == false)

        windowManager.clearGrabFor(windowID: 99)
        #expect(windowManager.interactiveGrabActive() == true)
        windowManager.clearGrabFor(windowID: 77)
        #expect(windowManager.interactiveGrabActive() == false)

        var edges = WireResizeEdges()
        edges.right = true
        edges.bottom = true
        windowManager.seedInteractiveStartContext(
            windowID: 88, cursorX: 0, cursorY: 0, startRect: rect)
        windowManager.beginInteractiveResize(windowID: 88, serial: 45, edges: edges)
        let resizeUpdate = try #require(
            windowManager.updateInteractiveGrab(cursorX: 20, cursorY: 30))
        #expect(resizeUpdate.mode == .resize)
        #expect(resizeUpdate.windowId == 88)
        #expect(resizeUpdate.rect.width == 120)
        #expect(resizeUpdate.rect.height == 110)
        #expect(resizeUpdate.needsResizeConfigure == true)

        windowManager.endInteractiveGrab()
        #expect(windowManager.interactiveGrabActive() == false)
    }

    @MainActor
    @Test func tileRegionPolicyComesFromWindowManager() {
        let output = LogicalRect(x: 100, y: 50, width: 1200, height: 800)

        let leftTile = windowManager.tileRegion(command: TileCommand(rawValue: 1)!, output: output)
        #expect(leftTile.action == .tile)
        #expect(leftTile.rect.x == 100)
        #expect(leftTile.rect.y == 50)
        #expect(leftTile.rect.width == 600)
        #expect(leftTile.rect.height == 800)
        #expect(leftTile.edges.left == true)
        #expect(leftTile.edges.right == false)
        #expect(leftTile.edges.top == true)
        #expect(leftTile.edges.bottom == true)

        let cornerTile = windowManager.tileRegion(
            command: TileCommand(rawValue: 6)!, output: output)
        #expect(cornerTile.action == .tile)
        #expect(cornerTile.rect.x == 700)
        #expect(cornerTile.rect.y == 50)
        #expect(cornerTile.rect.width == 600)
        #expect(cornerTile.rect.height == 400)
        #expect(cornerTile.edges.left == false)
        #expect(cornerTile.edges.right == true)
        #expect(cornerTile.edges.top == true)
        #expect(cornerTile.edges.bottom == false)

        let maximize = windowManager.tileRegion(command: TileCommand(rawValue: 9)!, output: output)
        #expect(maximize.action == .maximize)
        #expect(maximize.rect.x == 100)
        #expect(maximize.rect.y == 50)
        #expect(maximize.rect.width == 1200)
        #expect(maximize.rect.height == 800)
        #expect(maximize.edges.left == true)
        #expect(maximize.edges.right == true)
        #expect(maximize.edges.top == true)
        #expect(maximize.edges.bottom == true)
    }

    @MainActor
    @Test func nativeCommandPolicyMatchesWindowIdentity() {
        server.serverReset()
        windowManager.reset()

        // xdg toplevel with a native-Command app-id resolves to native.
        let kitty = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(1))
        server.window(id: kitty)?.appId = "kitty"
        #expect(windowManager.nativeCommandPolicy(windowID: kitty) == true)

        // The match is case-insensitive.
        let gnome = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(2))
        server.window(id: gnome)?.appId = "org.GNOME.Terminal"
        #expect(windowManager.nativeCommandPolicy(windowID: gnome) == true)

        // A non-native xdg app is translated (Command → Control).
        let editor = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(3))
        server.window(id: editor)?.appId = "com.example.editor"
        #expect(windowManager.nativeCommandPolicy(windowID: editor) == false)

        // Xwayland windows match on either X11 class or instance.
        let xfox = windowManager.xwaylandCreated(
            x11WindowID: 100, overrideRedirect: false, wantsKeyboardFocus: true)
        windowManager.xwaylandSetClass(
            windowID: xfox, windowClass: "firefox", instance: "Navigator")
        #expect(windowManager.nativeCommandPolicy(windowID: xfox) == true)

        // An unknown window id is not native.
        #expect(windowManager.nativeCommandPolicy(windowID: 999_999) == false)
    }

    @MainActor
    final class RecordingDesktopObserver: DesktopModelObserver {
        var batches: [[DesktopChange]] = []
        func desktopModelDidChange(_ changes: [DesktopChange]) { batches.append(changes) }
        var flat: [DesktopChange] { batches.flatMap { $0 } }
    }

    @MainActor
    @Test func desktopModelObservationReplaysSnapshotAndStreamsCoalesced() {
        server.serverReset()
        windowManager.reset()

        // A window that exists before registration is replayed as a snapshot add.
        let pre = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(1))
        let observer = RecordingDesktopObserver()
        server.addObserver(observer)
        #expect(observer.flat.contains(.windowAdded(pre)))

        // Live changes accumulate and dispatch on drain, not synchronously.
        let live = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(2))
        server.window(id: live)?.title = "A"
        server.window(id: live)?.title = "B"
        server.window(id: live)?.appId = "app"
        let batchesBeforeDrain = observer.batches.count
        #expect(observer.batches.count == batchesBeforeDrain)

        server.drainChanges()
        let batch = observer.batches.last ?? []
        #expect(batch.contains(.windowAdded(live)))
        // The two title sets + app-id set in one iteration coalesce to one change.
        #expect(batch.filter { $0 == .windowChanged(live) }.count == 1)

        // Focus + removal stream as their own events.
        _ = windowManager.server.windows.focus(id: live)
        server.drainChanges()
        #expect((observer.batches.last ?? []).contains(.focusChanged(live)))

        _ = server.destroyWindow(id: live)
        server.drainChanges()
        #expect((observer.batches.last ?? []).contains(.windowRemoved(live)))

        server.removeObserver(observer)
    }

    @MainActor
    @Test func projectedWindowFieldsNotifyObserversForForeignToplevel() {
        // The foreign-toplevel projection is a thin observer: it re-reads a window and
        // restreams title/app_id/state/output whenever the model reports the window
        // changed. This pins the model→observer contract it stands on — that every
        // field the projection mirrors records a change, idempotently and coalesced.
        server.serverReset()
        windowManager.reset()

        let id = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(1))
        let observer = RecordingDesktopObserver()
        server.addObserver(observer)
        guard let window = server.window(id: id) else {
            Issue.record("missing created window")
            return
        }

        func changedCountAfterDrain() -> Int {
            server.drainChanges()
            return (observer.batches.last ?? []).filter { $0 == .windowChanged(id) }.count
        }

        // Each mirrored field emits exactly one windowChanged on its own drain.
        window.mapped = true
        #expect(changedCountAfterDrain() == 1)
        window.title = "Editor"
        #expect(changedCountAfterDrain() == 1)
        window.appId = "org.example.Editor"
        #expect(changedCountAfterDrain() == 1)
        window.activeMaximized = true
        #expect(changedCountAfterDrain() == 1)
        window.activeFullscreen = true
        #expect(changedCountAfterDrain() == 1)
        window.currentOutputID = 5
        #expect(changedCountAfterDrain() == 1)
        window.mapped = false
        #expect(changedCountAfterDrain() == 1)

        // Re-setting a field to its current value records nothing: no drain batch, so
        // the projection produces no spurious wire traffic.
        let batchesBefore = observer.batches.count
        window.title = "Editor"
        window.appId = "org.example.Editor"
        server.drainChanges()
        #expect(observer.batches.count == batchesBefore)

        // Several mirrored fields changing in one iteration coalesce to one change —
        // one re-read covers them all.
        window.activeMaximized = false
        window.activeFullscreen = false
        window.currentOutputID = 9
        #expect(changedCountAfterDrain() == 1)

        server.removeObserver(observer)
    }

    @MainActor
    @Test func spaceChangesNotifyObserversForExtWorkspace() throws {
        // The ext_workspace projection is a thin observer: it maps spaceAdded/Changed/
        // Removed/Activated and windowSpaceChanged onto per-output group + workspace
        // handles. This pins the model→observer contract it stands on — that each space
        // mutation records the change the projection needs, with no spurious traffic.
        server.serverReset()
        windowManager.reset()

        let observer = RecordingDesktopObserver()
        server.addObserver(observer)

        // Adding a display creates its initial workspace → spaceAdded streams on drain.
        try seedConfigurePolicyDisplay(id: 7)
        server.drainChanges()
        let firstSpace = server.spacesActiveForDisplay(displayID: 7)
        #expect(firstSpace != 0)
        #expect((observer.batches.last ?? []).contains(.spaceAdded(firstSpace)))

        // Appending a workspace streams another spaceAdded.
        let second = server.spacesAppend(outputID: 7)
        server.drainChanges()
        #expect((observer.batches.last ?? []).contains(.spaceAdded(second)))

        // Switching the active workspace streams spaceActivated for that output/space.
        #expect(server.spacesSetActive(displayID: 7, spaceID: second))
        server.drainChanges()
        #expect((observer.batches.last ?? []).contains(.spaceActivated(output: 7, space: second)))

        // Re-activating the already-active workspace records nothing — no spurious done.
        let batchesBefore = observer.batches.count
        #expect(server.spacesSetActive(displayID: 7, spaceID: second))
        server.drainChanges()
        #expect(observer.batches.count == batchesBefore)

        // Assigning a window to a workspace streams windowSpaceChanged.
        let windowID = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(1))
        #expect(server.spacesAssignWindowToSpace(windowID: windowID, spaceID: firstSpace))
        server.drainChanges()
        #expect(
            (observer.batches.last ?? []).contains(
                .windowSpaceChanged(window: windowID, space: firstSpace)))

        // Removing an empty, inactive workspace streams spaceRemoved; the active one is
        // refused (still streams nothing).
        let third = server.spacesAppend(outputID: 7)
        server.drainChanges()
        #expect(server.spacesRemove(spaceID: third))
        server.drainChanges()
        #expect((observer.batches.last ?? []).contains(.spaceRemoved(third)))
        // `second` is active → removal refused → no event.
        let beforeRefused = observer.batches.count
        #expect(server.spacesRemove(spaceID: second) == false)
        server.drainChanges()
        #expect(observer.batches.count == beforeRefused)

        server.removeObserver(observer)
    }

    @MainActor
    @Test func fullscreenAndPopupPoliciesUseWindowManagerMethods() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var exceptID: UInt64 = 0
        var firstID: UInt64 = 0
        var secondID: UInt64 = 0
        var parentID: UInt64 = 0
        exceptID = try server.windowCreate(source: .xdg)
        firstID = try server.windowCreate(source: .xdg)
        secondID = try server.windowCreate(source: .xdg)
        parentID = try server.windowCreate(source: .xdg)

        guard let except = server.window(id: exceptID),
            let first = server.window(id: firstID),
            let second = server.window(id: secondID),
            let parent = server.window(id: parentID)
        else {
            Issue.record("missing created windows")
            return
        }

        for window in [except, first, second, parent] {
            window.currentOutputID = 7
            window.mapped = true
            window.managedAppWindow = true
        }
        except.activeFullscreen = true
        first.activeFullscreen = true
        second.requestedFullscreen = true

        let ids = try windowManager.fullscreenRelinquishPlan(outputID: 7, exceptID: exceptID)
        #expect(ids == [firstID, secondID])

        var parentRect = WireWindowRect()
        parentRect.width = 200
        parentRect.height = 100
        try server.windowSetGeometry(id: parentID, rect: parentRect)

        var positioner = WirePopupPositioner()
        positioner.sizeW = 50
        positioner.sizeH = 20
        positioner.anchorRectX = 10
        positioner.anchorRectY = 20
        positioner.anchorRectW = 100
        positioner.anchorRectH = 40
        positioner.anchor = 8
        positioner.gravity = 8
        positioner.offsetX = 5
        positioner.offsetY = -3

        let resolved = try #require(
            windowManager.resolvePopup(windowID: parentID, positioner: positioner))
        #expect(resolved.x == 115)
        #expect(resolved.y == 57)
        #expect(resolved.w == 50)
        #expect(resolved.h == 20)

        // A menu of a menu near the display's right edge opens to its left.
        let display = try #require(server.layout.display(id: 7)).logicalRect
        let content = parent.contentRect()
        positioner.constraintAdjustment = 4
        let flipped = try #require(
            windowManager.resolvePopup(
                windowID: parentID, parentX: display.x + display.width - content.x - 120,
                positioner: positioner))
        #expect(flipped.x == 10 - 50 + 5)
        #expect(flipped.y == 57)
    }

    @MainActor
    @Test func eachSentConfigureQueuesUntilItsAck() throws {
        server.serverReset()
        windowManager.reset()

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)

        let plan = ConfigurePlan(
            shouldConfigure: true,
            shouldPresent: false,
            isRedundant: false,
            targetRect: WindowRect(x: 10, y: 20, width: 300, height: 200),
            stateMask: XdgStateMask(),
            activeMaximized: false,
            activeFullscreen: false,
            specialOutputID: nil,
            layoutOutputID: nil,
            animates: false,
            clearRequestedSpecial: false
        )

        let queued1 = try #require(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 101, plan))
        #expect(queued1.serial == 101)
        let queued2 = try #require(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 102, plan))
        #expect(queued2.serial == 102)
        #expect(server.windowPendingConfigureCount(id: windowID) == 2)
    }

    @MainActor
    @Test func configurePlanInitialConfigureAckAndFirstCommit() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)

        let request = ConfigureRequest(windowID: windowID, reason: .initialMap)

        let plan = try #require(windowManager.planConfigure(request))
        #expect(plan.shouldConfigure == true)
        #expect(plan.targetRect.width > 1)

        let pending = try #require(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 101, plan))
        #expect(pending.serial == 101)
        #expect(server.windowPendingConfigureCount(id: windowID) == 1)

        #expect(bitmeadow_compositor_window_manager_report_configure_ack(windowID, 101) != nil)
        #expect(server.windowPendingConfigureCount(id: windowID) == 0)
    }

    /// Once back from maximized and moved, a window stays there when its
    /// focus changes.
    @MainActor
    @Test func aFocusChangeDoesNotReturnAWindowToWhereItWasRestored() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()
        let windowID = try server.windowCreate(source: .xdg)
        let window = try #require(server.window(id: windowID))
        window.mapped = true
        window.currentOutputID = 7
        let before = WindowRect(x: 80, y: 90, width: 640, height: 480)
        window.setFrame(before)
        func change(serial: UInt32) throws -> WindowRect {
            let plan = try #require(
                windowManager.planConfigure(
                    ConfigureRequest(windowID: windowID, reason: .stateChange)))
            _ = windowManager.recordConfigureSent(windowID: windowID, serial: serial, plan: plan)
            _ = window.consumeAckedConfigure(serial: serial)
            window.setFrame(plan.targetRect)
            return plan.targetRect
        }
        window.requestedMaximized = true
        #expect(try change(serial: 1) != before)
        window.requestedMaximized = false
        #expect(try change(serial: 2) == before)

        let moved = WindowRect(x: 300, y: 200, width: 700, height: 500)
        window.setFrame(moved)
        #expect(try change(serial: 3) == moved)
    }

    @MainActor
    @Test func firstMapPlacementCentersFloatingWindowOnItsOutput() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)
        server.window(id: windowID)?.currentOutputID = 7

        // A floating window's committed size is centered on its 1600x900 output:
        // (1600-800)/2 = 400, (900-600)/2 = 150.
        let rect = windowManager.centeredFirstMapRect(
            windowID: windowID, contentWidth: 800, contentHeight: 600)
        #expect(rect?.x == 400)
        #expect(rect?.y == 150)
        #expect(rect?.width == 800)
        #expect(rect?.height == 600)
    }

    @MainActor
    @Test func aFirstMapLargerThanItsWorkAreaIsFittedToIt() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()
        let windowID = try server.windowCreate(source: .xdg)
        let window = try #require(server.window(id: windowID))
        window.currentOutputID = 7

        // Within the 1600x900 output, it is left alone.
        window.setFrame(WindowRect(x: 100, y: 50, width: 800, height: 600))
        #expect(windowManager.fittedFirstMapRect(windowID: windowID) == nil)

        // Taller than the output, it takes the output's height, from its top.
        window.setFrame(WindowRect(x: 100, y: 50, width: 800, height: 1000))
        #expect(
            windowManager.fittedFirstMapRect(windowID: windowID)
                == WindowRect(x: 100, y: 0, width: 800, height: 900))

        // Wider and taller, it takes the whole work area.
        window.setFrame(WindowRect(x: 0, y: 0, width: 2000, height: 1000))
        #expect(
            windowManager.fittedFirstMapRect(windowID: windowID)
                == WindowRect(x: 0, y: 0, width: 1600, height: 900))

        // A fullscreen window is not a floating one to fit.
        window.requestedFullscreen = true
        #expect(windowManager.fittedFirstMapRect(windowID: windowID) == nil)
    }

    @MainActor
    @Test func firstMapPlacementCentersDialogOverParentAndSkipsSpecial() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var parentID: UInt64 = 0
        var dialogID: UInt64 = 0
        parentID = try server.windowCreate(source: .xdg)
        dialogID = try server.windowCreate(source: .xdg)
        guard let parent = server.window(id: parentID),
            let dialog = server.window(id: dialogID)
        else {
            Issue.record("missing created windows")
            return
        }
        parent.currentOutputID = 7
        parent.mapped = true
        parent.setFrame(WindowRect(x: 200, y: 100, width: 1000, height: 700))
        dialog.parentWindowID = parentID

        // A dialog is centered over its parent's rect, not its output:
        // 200 + (1000-400)/2 = 500, 100 + (700-300)/2 = 300.
        let rect = windowManager.centeredFirstMapRect(
            windowID: dialogID, contentWidth: 400, contentHeight: 300)
        #expect(rect?.x == 500)
        #expect(rect?.y == 300)

        // A special (fullscreen) window owns its placement — no centering.
        dialog.requestedFullscreen = true
        #expect(
            windowManager.centeredFirstMapRect(
                windowID: dialogID, contentWidth: 400, contentHeight: 300) == nil)
    }

    @MainActor
    @Test func mapFocusPolicyComesFromWindowManager() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var targetID: UInt64 = 0
        var fullscreenID: UInt64 = 0
        targetID = try server.windowCreate(source: .xdg)
        fullscreenID = try server.windowCreate(source: .xdg)

        guard let target = server.window(id: targetID),
            let fullscreen = server.window(id: fullscreenID)
        else {
            Issue.record("missing created windows")
            return
        }

        target.currentOutputID = 7
        target.mapped = true
        fullscreen.currentOutputID = 7
        fullscreen.mapped = true
        fullscreen.activeFullscreen = true
        fullscreen.managedAppWindow = true

        #expect(windowManager.evaluateFocusOnMap(windowID: targetID) == false)

        target.level = 1
        #expect(windowManager.evaluateFocusOnMap(windowID: targetID) == true)

        target.level = 0
        target.wantsKeyboardFocus = false
        #expect(windowManager.evaluateFocusOnMap(windowID: targetID) == false)
    }

    @MainActor
    @Test func resizeConfigureWaitsForDelayedAckBeforeConsumingPending() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)

        let request = ConfigureRequest(
            windowID: windowID,
            reason: .resize,
            targetRect: WindowRect(x: 10, y: 20, width: 900, height: 700),
            resizing: true
        )

        let plan = try #require(windowManager.planConfigure(request))
        #expect(plan.stateMask.contains(.resizing))

        #expect(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 200, plan) != nil)
        #expect(bitmeadow_compositor_window_manager_report_configure_ack(windowID, 199) == nil)
        #expect(server.windowPendingConfigureCount(id: windowID) == 1)
        #expect(bitmeadow_compositor_window_manager_report_configure_ack(windowID, 200) != nil)
        #expect(server.windowPendingConfigureCount(id: windowID) == 0)
    }

    @MainActor
    @Test func finishingResizeConfiguresTheSameGeometryToClearResizingState() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        let windowID = try server.windowCreate(source: .xdg)
        let target = WindowRect(x: 10, y: 20, width: 900, height: 700)
        let resizing = try #require(
            windowManager.planConfigure(
                ConfigureRequest(
                    windowID: windowID,
                    reason: .resize,
                    targetRect: target,
                    resizing: true)))
        _ = windowManager.recordConfigureSent(
            windowID: windowID,
            serial: 200,
            plan: resizing)

        let finished = try #require(
            windowManager.planConfigure(
                ConfigureRequest(
                    windowID: windowID,
                    reason: .move,
                    targetRect: target,
                    resizing: false)))
        #expect(finished.shouldConfigure)
        #expect(!finished.stateMask.contains(.resizing))
    }

    /// A window that opens maximized never had a place of its own, and returns
    /// to where a window opens rather than to the desktop's corner.
    @MainActor
    @Test func aWindowThatOpensMaximizedReturnsToWhereWindowsOpen() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()
        let windowID = try server.windowCreate(source: .xdg)
        let window = try #require(server.window(id: windowID))
        window.requestedMaximized = true
        let request = ConfigureRequest(windowID: windowID, reason: .stateChange)
        let opening = try #require(windowManager.planConfigure(request))
        #expect(opening.stateMask.contains(.maximized))
        #expect(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 501, opening) != nil
        )

        server.windowClearRequestedSpecial(id: windowID)
        let restoring = try #require(windowManager.planConfigure(request))
        #expect(!restoring.stateMask.contains(.maximized))
        #expect(restoring.targetRect == WindowRect(x: 400, y: 150, width: 800, height: 600))
    }

    @MainActor
    @Test func fullscreenExitPreservesSwiftRestoreRect() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)
        var rect = WireWindowRect()
        rect.x = 80
        rect.y = 90
        rect.width = 640
        rect.height = 480
        try server.windowSetGeometry(id: windowID, rect: rect)

        guard let window = server.window(id: windowID) else {
            Issue.record("missing created window")
            return
        }
        window.requestedFullscreen = true
        window.currentOutputID = 7

        var plan = try #require(
            windowManager.planConfigure(
                ConfigureRequest(windowID: windowID, reason: .stateChange)
            ))
        #expect(plan.stateMask.contains(.fullscreen))

        #expect(window.restoreRect?.x == 80)
        #expect(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 501, plan) != nil)

        server.windowClearRequestedSpecial(id: windowID)
        plan = try #require(
            windowManager.planConfigure(
                ConfigureRequest(windowID: windowID, reason: .stateChange)
            ))
        #expect(!plan.stateMask.contains(.fullscreen))
        #expect(plan.targetRect.x == 80)
        #expect(plan.targetRect.width == 640)
    }

    @MainActor
    @Test func managedWindowRequestsRespectRoleMappingAndDestruction() throws {
        let xdg = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(1))
        let x11 = windowManager.xwaylandCreated(
            x11WindowID: 42, overrideRedirect: false, wantsKeyboardFocus: true)
        for id in [xdg, x11] {
            let window = try #require(server.window(id: id))
            #expect(!windowManager.canActivate(windowID: id))
            #expect(!windowManager.requestMaximize(windowID: id, requested: true, from: .desktop))
            #expect(
                !windowManager.requestMaximize(
                    windowID: id, requested: true, from: id == xdg ? .xwayland : .xdg))
            #expect(!window.requestedMaximized)
            window.surfaceObjectId = UInt32(id)
            window.mapped = true
            #expect(windowManager.canActivate(windowID: id))
            if id == xdg {
                #expect(windowManager.requestMaximize(windowID: id, requested: true, from: .xdg))
            } else {
                let plan = windowManager.xwaylandHandleStateRequest(
                    XwaylandStateRequest(
                        windowID: id, action: 1,
                        stateMask: UInt64(xwaylandNetStateMaximizedVert), sourceIndication: 1))
                #expect(plan.requestConfigure)
            }
            #expect(window.requestedMaximized)
            #expect(windowManager.requestMaximize(windowID: id, requested: false, from: .desktop))
            #expect(!window.requestedMaximized)
            window.minimized = true
            #expect(!windowManager.canActivate(windowID: id))
            window.minimized = false
            if id == xdg {
                windowManager.xdgDestroyed(windowID: id)
            } else {
                windowManager.xwaylandDestroyed(windowID: id)
            }
            #expect(!windowManager.canActivate(windowID: id))
            #expect(!windowManager.requestMaximize(windowID: id, requested: true, from: .desktop))
            server.destroyWindow(id: id)
            #expect(server.window(id: id) == nil)
        }
    }

    @Test func unmanagedWindowsAndInvalidStateMessagesCannotRequestLayout() throws {
        for unmanaged in [true, false] {
            let id = windowManager.xwaylandCreated(
                x11WindowID: unmanaged ? 1 : 2, overrideRedirect: unmanaged,
                wantsKeyboardFocus: true)
            let window = try #require(server.window(id: id))
            window.mapped = true
            window.surfaceObjectId = UInt32(id)
            let plan = windowManager.xwaylandHandleStateRequest(
                XwaylandStateRequest(
                    windowID: id, action: unmanaged ? 1 : 3,
                    stateMask: UInt64(xwaylandNetStateMaximizedVert), sourceIndication: 1))
            #expect(!plan.handled && !plan.activate && !plan.raise && !plan.requestConfigure)
            #expect(!window.requestedMaximized)
            if unmanaged {
                #expect(!windowManager.canActivate(windowID: id))
                #expect(
                    !windowManager.requestMaximize(windowID: id, requested: true, from: .desktop))
            }
        }
    }

    @Test func maximizePlanSurvivesOutputMigration() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()
        try seedConfigurePolicyDisplay(id: 9, x: 1600)

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)
        guard let window = server.window(id: windowID) else {
            Issue.record("missing created window")
            return
        }
        window.requestedMaximized = true
        window.currentOutputID = 7
        window.specialOutputID = 7

        let plan = try #require(
            windowManager.planConfigure(
                ConfigureRequest(windowID: windowID, reason: .stateChange)
            ))
        #expect(plan.stateMask.contains(.maximized))

        var usable = WireUsableArea()
        usable.w = 1600
        usable.h = 900
        var migratedRect = WireWindowRect()
        migratedRect.x = 1600
        migratedRect.width = 1600
        migratedRect.height = 900
        var managed: UInt8 = 0
        var changed: UInt8 = 0
        var specialChanged: UInt8 = 0
        let migrationResult = unsafe bitmeadow_compositor_window_manager_migrate_off_output(
            windowID,
            7,
            1, 9,
            1, usable,
            1, usable,
            1, migratedRect,
            1, migratedRect,
            &managed,
            &changed,
            &specialChanged
        )
        #expect(migrationResult == 1)
        #expect(specialChanged == 1)
    }

    @MainActor
    @Test func tileConfigurePlanOwnsEdgesAndGeometry() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)
        let request = ConfigureRequest(
            windowID: windowID,
            reason: .tile,
            targetRect: WindowRect(width: 800, height: 900),
            targetOutputID: 7,
            tileEdges: TileEdges(left: true, top: true, bottom: true)
        )

        let plan = try #require(windowManager.planConfigure(request))
        #expect(plan.shouldConfigure == true)
        #expect(plan.stateMask.contains(.tiledLeft))
        #expect(plan.stateMask.contains(.tiledTop))
        #expect(plan.targetRect.width == 800)
    }

    @MainActor
    @Test func xwaylandStateRequestsUseConfigurePlanGeometry() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        let windowID = windowManager.xwaylandCreated(
            x11WindowID: 0x70001, overrideRedirect: false, wantsKeyboardFocus: true)
        let request = XwaylandStateRequest(
            windowID: windowID,
            action: 1,
            stateMask: UInt64(xwaylandNetStateFullscreen),
            sourceIndication: 0
        )
        let statePlan = windowManager.xwaylandHandleStateRequest(request)
        #expect(statePlan.requestConfigure == true)

        let plan = try #require(
            windowManager.planConfigure(
                ConfigureRequest(windowID: windowID, reason: .xwaylandStateRequest)
            ))
        #expect(plan.activeFullscreen == true)
        #expect(plan.targetRect.width == 1600)
        #expect(plan.targetRect.height == 900)
    }

    @MainActor
    @Test func staleConfigureAckIsIgnored() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)
        let plan = try #require(
            windowManager.planConfigure(
                ConfigureRequest(windowID: windowID, reason: .initialMap)
            ))
        #expect(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 300, plan) != nil)
        #expect(bitmeadow_compositor_window_manager_report_configure_ack(windowID, 299) == nil)
        #expect(server.windowPendingConfigureCount(id: windowID) == 1)
    }

    @MainActor
    @Test func configureAckAppliesTheConfiguredStatesAndLeavesTheFrame() throws {
        server.serverReset()
        windowManager.reset()

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)

        let plan = ConfigurePlan(
            shouldConfigure: true,
            shouldPresent: false,
            isRedundant: false,
            targetRect: WindowRect(x: 40, y: 50, width: 640, height: 480),
            stateMask: XdgStateMask(),
            activeMaximized: true,
            activeFullscreen: false,
            specialOutputID: 7,
            layoutOutputID: nil,
            animates: false,
            clearRequestedSpecial: false
        )

        let before = try server.windowGetGeometry(id: windowID)
        #expect(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 501, plan) != nil)
        #expect(server.windowPendingConfigureCount(id: windowID) == 1)
        #expect(bitmeadow_compositor_window_manager_report_configure_ack(windowID, 501) != nil)
        #expect(server.windowPendingConfigureCount(id: windowID) == 0)

        // The ack latches the configure's states. The frame is the layout
        // transaction's: it changes when the client's buffer for the configure
        // latches, not at the ack.
        let geometry = try server.windowGetGeometry(id: windowID)
        #expect(geometry == before)
        #expect(server.windowGetActiveMaximized(id: windowID))
        #expect(!server.windowGetActiveFullscreen(id: windowID))
        #expect(server.window(id: windowID)?.specialOutputID == 7)
    }

    @MainActor
    @Test func windowDestroyDuringInFlightConfigureDropsPendingState() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()

        let windowID = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(0x5501))
        #expect(windowID != 0)

        let plan = try #require(
            windowManager.planConfigure(
                ConfigureRequest(windowID: windowID, reason: .initialMap)
            ))
        #expect(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 401, plan) != nil)
        #expect(server.windowPendingConfigureCount(id: windowID) == 1)

        windowManager.xdgDestroyed(windowID: windowID)
        try server.windowDestroy(id: windowID)
        #expect(windowManager.xdgRole(windowID: windowID) == nil)
        #expect(server.window(id: windowID) == nil)

        #expect(server.windowPendingConfigureCount(id: windowID) == 0)
        #expect(server.window(id: windowID)?.protocolState.latest == nil)
        #expect(server.window(id: windowID)?.protocolState.configure(forAckSerial: 401) == nil)
        #expect(bitmeadow_compositor_window_manager_report_configure_ack(windowID, 401) == nil)
    }

    @MainActor
    @Test func outputNormalizationPolicyComesFromWindowManager() throws {
        server.serverReset()
        windowManager.reset()

        var mode = WireDisplayMode()
        mode.pixelWidth = 1000
        mode.pixelHeight = 800
        server.applyDisplay(OutputState(id: 9, name: "Test", mode: mode), primary: true)

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)

        guard let window = server.window(id: windowID) else {
            Issue.record("missing created window")
            return
        }
        window.currentOutputID = 7
        window.preferredOutputID = 7
        window.specialOutputID = 7
        window.restoreOutputID = 7
        window.requestedFullscreen = true
        window.restoreRect = WindowRect(x: 10, y: 10, width: 400, height: 300)

        var translated = WireWindowRect()
        translated.x = 1600
        translated.y = 100
        translated.width = 400
        translated.height = 300
        #expect(
            bitmeadow_compositor_window_manager_normalize_output_state(
                windowID, 9, 1, translated, 9)
                == 1)

        #expect(window.currentOutputID == 9)
        #expect(window.preferredOutputID == 9)
        #expect(window.specialOutputID == 9)
        #expect(window.restoreOutputID == 9)
        #expect(window.restoreRect?.x == 1600)
    }

    @MainActor
    @Test func outputMigrationPolicyMutatesWindowManagerStateAndPendingConfigures() throws {
        server.serverReset()
        windowManager.reset()

        var mode = WireDisplayMode()
        mode.pixelWidth = 1600
        mode.pixelHeight = 900
        mode.refreshMhz = 60000
        server.applyDisplay(OutputState(id: 7, name: "Test", mode: mode), primary: true)
        server.applyDisplay(
            OutputState(id: 9, name: "Test", mode: mode, logicalX: 1600), primary: true)

        var windowID: UInt64 = 0
        windowID = try server.windowCreate(source: .xdg)
        guard let window = server.window(id: windowID) else {
            Issue.record("missing created window")
            return
        }
        window.currentOutputID = 7
        window.preferredOutputID = 7
        window.specialOutputID = 7
        window.restoreOutputID = 7
        window.activeFullscreen = true
        window.restoreRect = WindowRect(x: 100, y: 100, width: 500, height: 400)

        let pendingPlan = ConfigurePlan(
            shouldConfigure: true,
            shouldPresent: false,
            isRedundant: false,
            targetRect: WindowRect(width: 1600, height: 900),
            stateMask: XdgStateMask(),
            activeMaximized: false,
            activeFullscreen: true,
            specialOutputID: 7,
            layoutOutputID: nil,
            animates: false,
            clearRequestedSpecial: false
        )
        #expect(
            bitmeadow_compositor_window_manager_record_configure_sent(windowID, 11, pendingPlan)
                != nil)

        var usable = WireUsableArea()
        usable.w = 1600
        usable.h = 900
        var fullscreen = WireWindowRect()
        fullscreen.x = 1600
        fullscreen.width = 1600
        fullscreen.height = 900
        let maximized = fullscreen

        var managed: UInt8 = 0
        var changed: UInt8 = 0
        var specialChanged: UInt8 = 0
        let migrationResult = unsafe bitmeadow_compositor_window_manager_migrate_off_output(
            windowID,
            7,
            1, 9,
            1, usable,
            1, usable,
            1, fullscreen,
            1, maximized,
            &managed,
            &changed,
            &specialChanged
        )
        #expect(migrationResult == 1)
        #expect(managed == 1)
        #expect(changed == 1)
        #expect(specialChanged == 1)

        #expect(window.currentOutputID == 9)
        #expect(window.preferredOutputID == 9)
        #expect(window.specialOutputID == 9)
        #expect(window.restoreOutputID == 9)

        let queriedPending = try #require(server.window(id: windowID)?.protocolState.latest)
        #expect(queriedPending.specialOutputID == 9)
        #expect(queriedPending.rect.x == 1600)
    }

    @MainActor
    @Test func theFrontLayerSurfaceAskingExclusivelyHoldsTheKeyboard() {
        windowManager.reset()
        func record(
            _ id: UInt64, layer: UInt32, keyboard: Int32, mapped: Bool = true
        ) -> LayerSurfaceRecord {
            var record = layerSurfaceRecord(
                id: id, outputID: 7, anchor: 0, exclusiveZone: 0, mapped: mapped)
            record.layer = layer
            record.keyboardInteractivity = keyboard
            return record
        }
        var policy = windowManager.layerShellPolicy
        defer { windowManager.reset() }

        // No keyboard, on demand, beneath the windows, or unmapped: none holds it.
        policy.register(record(1, layer: 2, keyboard: 0))
        policy.register(record(2, layer: 3, keyboard: 2))
        policy.register(record(3, layer: 1, keyboard: 1))
        policy.register(record(4, layer: 3, keyboard: 1, mapped: false))
        #expect(policy.exclusiveKeyboardSurface(holding: nil) == nil)

        // The higher layer wins; on one layer the holder keeps it.
        policy.register(record(6, layer: 2, keyboard: 1))
        #expect(policy.exclusiveKeyboardSurface(holding: nil) == 6)
        policy.register(record(5, layer: 2, keyboard: 1))
        #expect(policy.exclusiveKeyboardSurface(holding: 6) == 6)
        #expect(policy.exclusiveKeyboardSurface(holding: nil) == 5)
        policy.register(record(7, layer: 3, keyboard: 1))
        #expect(policy.exclusiveKeyboardSurface(holding: 6) == 7)

        policy.unregister(id: 7)
        policy.unregister(id: 6)
        #expect(policy.exclusiveKeyboardSurface(holding: 6) == 5)
    }

    @MainActor
    @Test func layerShellPolicyComputesExclusiveZones() throws {
        server.serverReset()
        windowManager.reset()
        try seedConfigurePolicyDisplay()
        try seedConfigurePolicyDisplay(id: 9, x: 1600)

        let top = layerSurfaceRecord(
            id: 10,
            outputID: 7,
            anchor: 1 | 4 | 8,
            exclusiveZone: 20,
            marginTop: 5
        )
        let left = layerSurfaceRecord(
            id: 11,
            outputID: 7,
            anchor: 1 | 2 | 4,
            exclusiveZone: 10,
            marginLeft: 2
        )

        #expect(windowManager.layerShellPolicy.register(top) == true)
        #expect(windowManager.layerShellPolicy.register(left) == true)

        let zones = try #require(windowManager.layerShellPolicy.recalcZones(outputID: 7))
        #expect(zones.top == 25)
        #expect(zones.left == 12)
        #expect(windowManager.layerShellPolicy.hasMappedSurface(outputID: 7) == true)

        var topUnmapped = top
        topUnmapped.mapped = false
        windowManager.layerShellPolicy.update(topUnmapped)
        let zonesAfterUnmap = try #require(windowManager.layerShellPolicy.recalcZones(outputID: 7))
        #expect(zonesAfterUnmap.top == 0)
        #expect(zonesAfterUnmap.left == 12)

        windowManager.layerShellPolicy.unregister(id: 10)

        let resolvedOutput = windowManager.layerShellPolicy.resolveOutput(
            requestedID: 0, namespace: "panel", server: server)
        #expect(resolvedOutput != nil)
        #expect((resolvedOutput ?? 0) != 0)
    }

    @MainActor
    @Test func xdgRoleStateSurfaceMutatesWindowManagerRecords() {
        server.serverReset()
        windowManager.reset()

        let windowID = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(0xabc))
        #expect(windowID != 0)
        #expect(server.window(id: windowID)?.source == .xdg)

        // Title/app-id are normalized onto the Window model (the single metadata
        // home); parent + special-mode requests still flow through the role surface.
        server.window(id: windowID)?.title = "Terminal"
        server.window(id: windowID)?.appId = "org.example.Terminal"
        windowManager.xdgSetParent(windowID: windowID, parentWindowID: 42)
        windowManager.requestFullscreen(windowID: windowID, target: 7)

        let role = windowManager.xdgRole(windowID: windowID)
        #expect(server.window(id: windowID)?.title == "Terminal")
        #expect(server.window(id: windowID)?.appId == "org.example.Terminal")
        #expect(role?.parentWindowID == 42)
        #expect(role?.requestedFullscreenTarget == 7)
        #expect(server.window(id: windowID)?.requestedFullscreen == true)
        windowManager.requestMaximize(windowID: windowID, requested: true, from: .xdg)
        #expect(role?.requestedFullscreenTarget == nil)
        #expect(server.window(id: windowID)?.requestedFullscreen == false)
        #expect(server.window(id: windowID)?.requestedMaximized == true)

        windowManager.unsetFullscreen(windowID: windowID)
        windowManager.requestMaximize(windowID: windowID, requested: false, from: .xdg)
        #expect(server.window(id: windowID)?.requestedFullscreen == false)
        #expect(server.window(id: windowID)?.requestedMaximized == false)

        windowManager.xdgDestroyed(windowID: windowID)
        #expect(windowManager.xdgRole(windowID: windowID) == nil)
    }

    @MainActor
    @Test func xdgRoleIdentityIsWindowPrimaryWithToplevelIndex() throws {
        server.serverReset()
        windowManager.reset()

        let first = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(0xabc))
        let duplicate = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(0xabc))
        #expect(duplicate == first)
        #expect(windowManager.xdgRole(windowID: first)?.xdgToplevelID == XdgToplevelID(0xabc))

        windowManager.xdgDestroyed(windowID: first)
        #expect(windowManager.xdgRole(windowID: first) == nil)
        try server.windowDestroy(id: first)

        let second = windowManager.xdgCreated(xdgToplevelID: XdgToplevelID(0xabc))
        #expect(second != 0)
        #expect(second != first)
        #expect(windowManager.xdgRole(windowID: second)?.xdgToplevelID == XdgToplevelID(0xabc))
    }

    @MainActor
    @Test func xwaylandRoleStateSurfaceMutatesWindowManagerRecords() {
        server.serverReset()
        windowManager.reset()

        let windowID = windowManager.xwaylandCreated(
            x11WindowID: 0x12004, overrideRedirect: false, wantsKeyboardFocus: true)
        #expect(windowID != 0)
        #expect(server.window(id: windowID)?.source == .xwayland)
        #expect(server.window(id: windowID)?.wantsKeyboardFocus == true)

        windowManager.xwaylandSetTitle(windowID: windowID, title: "XTerm")
        windowManager.xwaylandSetClass(windowID: windowID, windowClass: "XTermClass")
        let metadata = XwaylandWindowMetadata(
            x11WindowID: 0x12004,
            transientForX11: 0,
            windowTypeMask: UInt64(xwaylandWindowTypeDialog),
            netStateMask: 0,
            protocolMask: UInt32(xwaylandProtocolTakeFocus),
            pid: 0,
            userTime: 0,
            overrideRedirect: false,
            inputHint: false,
            urgent: false,
            decorationsOff: false
        )
        windowManager.xwaylandApplyMetadata(windowID: windowID, metadata: metadata)

        let role = windowManager.xwaylandRole(windowID: windowID)
        #expect(role?.x11WindowID == 0x12004)
        #expect(role?.title == "XTerm")
        #expect(role?.windowClass == "XTermClass")
        #expect(role?.focusModel == .globallyActive)
        #expect(role?.windowTypes.contains(.dialog) == true)
        #expect(role?.wantsKeyboardFocus == true)
        #expect(server.window(id: windowID)?.wantsKeyboardFocus == true)

        windowManager.xwaylandDestroyed(windowID: windowID)
        #expect(windowManager.xwaylandRole(windowID: windowID) == nil)
    }

    @MainActor
    @Test func xwaylandRoleIdentityIsWindowPrimaryWithXIDIndex() throws {
        server.serverReset()
        windowManager.reset()

        let parent = windowManager.xwaylandCreated(
            x11WindowID: 0x12004, overrideRedirect: false, wantsKeyboardFocus: true)
        let duplicate = windowManager.xwaylandCreated(
            x11WindowID: 0x12004, overrideRedirect: false, wantsKeyboardFocus: true)
        #expect(duplicate == parent)

        let child = windowManager.xwaylandCreated(
            x11WindowID: 0x12005, overrideRedirect: false, wantsKeyboardFocus: true)
        let childMetadata = XwaylandWindowMetadata(
            x11WindowID: 0x12005,
            transientForX11: 0x12004,
            windowTypeMask: 0,
            netStateMask: 0,
            protocolMask: 0,
            pid: 0,
            userTime: 0,
            overrideRedirect: false,
            inputHint: true,
            urgent: false,
            decorationsOff: false
        )
        windowManager.xwaylandApplyMetadata(windowID: child, metadata: childMetadata)
        #expect(windowManager.xwaylandRole(windowID: child)?.parentWindowID == parent)

        windowManager.xwaylandDestroyed(windowID: parent)
        #expect(windowManager.xwaylandRole(windowID: parent) == nil)
        try server.windowDestroy(id: parent)

        let replacement = windowManager.xwaylandCreated(
            x11WindowID: 0x12004, overrideRedirect: false, wantsKeyboardFocus: true)
        #expect(replacement != 0)
        #expect(replacement != parent)
        windowManager.xwaylandApplyMetadata(windowID: child, metadata: childMetadata)
        #expect(windowManager.xwaylandRole(windowID: child)?.parentWindowID == replacement)
    }

    @MainActor
    @Test func xwaylandMetadataLateUpdatesFlowThroughSwift() {
        server.serverReset()
        windowManager.reset()

        let windowID = windowManager.xwaylandCreated(
            x11WindowID: 0x20001, overrideRedirect: false, wantsKeyboardFocus: true)
        windowManager.xwaylandApplyMetadata(
            windowID: windowID,
            metadata: XwaylandWindowMetadata(
                x11WindowID: 0x20001,
                transientForX11: 0,
                windowTypeMask: UInt64(xwaylandWindowTypeNormal),
                netStateMask: 0,
                protocolMask: 0,
                pid: 0,
                userTime: 0,
                overrideRedirect: false,
                inputHint: true,
                urgent: false,
                decorationsOff: false
            )
        )

        windowManager.xwaylandApplyMetadata(
            windowID: windowID,
            metadata: XwaylandWindowMetadata(
                x11WindowID: 0x20001,
                transientForX11: 0,
                windowTypeMask: UInt64(xwaylandWindowTypeDialog),
                netStateMask: UInt64(xwaylandNetStateDemandsAttention),
                protocolMask: 0,
                pid: 0,
                userTime: 0,
                overrideRedirect: false,
                inputHint: true,
                urgent: false,
                decorationsOff: true
            )
        )

        let role = windowManager.xwaylandRole(windowID: windowID)
        #expect(role?.windowTypes.contains(.dialog) == true)
        #expect(role?.urgent == true)
        #expect(role?.decorationsOff == true)
    }

    /// The metadata of an X window of `types` that asks for nothing else.
    private func xMetadata(
        _ id: UInt64, types: Int = 0, states: Int = 0, overrideRedirect: Bool = false,
        undecorated: Bool = false
    ) -> XwaylandWindowMetadata {
        XwaylandWindowMetadata(
            x11WindowID: id, transientForX11: 0, windowTypeMask: UInt64(types),
            netStateMask: UInt64(states),
            protocolMask: 0, pid: 0, userTime: 0, overrideRedirect: overrideRedirect,
            inputHint: true, urgent: false, decorationsOff: undecorated)
    }

    /// The state property is the client's word on how its window opens. Read
    /// again later, it undoes nothing requested since.
    @MainActor
    @Test func anXWindowsStatePropertyCountsUntilItOpens() throws {
        server.serverReset()
        windowManager.reset()
        let maximized = Int(xwaylandNetStateMaximizedVert) | Int(xwaylandNetStateMaximizedHorz)
        let fullscreen = Int(xwaylandNetStateFullscreen)
        let id = windowManager.xwaylandCreated(
            x11WindowID: 0x20004, overrideRedirect: false, wantsKeyboardFocus: true)
        let window = try #require(server.window(id: id))
        windowManager.xwaylandApplyMetadata(
            windowID: id, metadata: xMetadata(0x20004, states: maximized))
        #expect(window.requestedMaximized && !window.requestedFullscreen)

        window.mapped = true
        for action in [1, 0] as [UInt32] {
            _ = windowManager.xwaylandHandleStateRequest(
                XwaylandStateRequest(
                    windowID: id, action: action, stateMask: UInt64(fullscreen),
                    sourceIndication: 0))
            for stale in [0, maximized, fullscreen, maximized | fullscreen] {
                windowManager.xwaylandApplyMetadata(
                    windowID: id, metadata: xMetadata(0x20004, states: stale))
                #expect(window.requestedMaximized)
                #expect(window.requestedFullscreen == (action == 1))
            }
        }
    }

    /// An X client that draws its own titlebar gets no second one, and its
    /// content stays where it shows.
    @MainActor
    @Test func anXWindowThatAsksForNoTitlebarHasNone() throws {
        server.serverReset()
        windowManager.reset()
        let id = windowManager.xwaylandCreated(
            x11WindowID: 0x20003, overrideRedirect: false, wantsKeyboardFocus: true)
        let window = try #require(server.window(id: id))
        windowManager.xwaylandApplyMetadata(windowID: id, metadata: xMetadata(0x20003))
        #expect(window.frameView.hasTitlebar)

        window.setFrame(WindowRect(x: 50, y: 60, width: 300, height: 200))
        window.mapped = true
        let content = window.contentRect(forFrameRect: window.frame)
        windowManager.xwaylandApplyMetadata(
            windowID: id, metadata: xMetadata(0x20003, undecorated: true))
        #expect(!window.frameView.hasTitlebar)
        #expect(window.styleMask.contains(.resizable))
        #expect(window.frame == content)
    }

    /// The keyboard goes to an X launcher, which has no other window to read it
    /// through, and to no menu or tooltip. None of them becomes key.
    @MainActor
    @Test func onlyAnXWindowOnItsOwnNeedsTheKeyboardToGrabIt() throws {
        server.serverReset()
        windowManager.reset()
        for (index, (types, needs)) in [
            (0, true), (Int(xwaylandWindowTypeDialog), true),
            (Int(xwaylandWindowTypePopupMenu), false), (Int(xwaylandWindowTypeCombo), false),
            (Int(xwaylandWindowTypeTooltip), false), (Int(xwaylandWindowTypeDnd), false),
        ].enumerated() {
            let xid = UInt64(0x21000 + index)
            let id = windowManager.xwaylandCreated(
                x11WindowID: xid, overrideRedirect: true, wantsKeyboardFocus: true)
            windowManager.xwaylandApplyMetadata(
                windowID: id, metadata: xMetadata(xid, types: types, overrideRedirect: true))
            let role = try #require(windowManager.xwaylandRole(windowID: id))
            #expect(role.needsKeyboardToGrab == needs, "type \(types)")
            #expect(server.window(id: id)?.wantsKeyboardFocus == false)
        }
    }

    /// A window opens where its client put it, with its top edge on the output,
    /// or like any other where it would not show at all.
    @MainActor
    @Test func aWindowItsClientPlacedOpensWithinReach() throws {
        server.serverReset()
        windowManager.reset()
        var mode = WireDisplayMode()
        mode.pixelWidth = 1000
        mode.pixelHeight = 800
        mode.refreshMhz = 60_000
        server.applyDisplay(OutputState(id: 9, name: "Test", mode: mode), primary: true)
        let window = server.createWindow(source: .xwayland)
        func opens(_ x: Double, _ y: Double) -> WindowRect? {
            window.setFrame(WindowRect(x: x, y: y, width: 200, height: 100))
            return windowManager.constrainedFirstMapRect(windowID: window.id)
        }
        #expect(opens(30, 40) == WindowRect(x: 30, y: 40, width: 200, height: 100))
        #expect(opens(-20, -40) == WindowRect(x: -20, y: 0, width: 200, height: 100))
        #expect(opens(4000, 40) == WindowRect(x: 400, y: 350, width: 200, height: 100))
    }

    @MainActor
    @Test func xwaylandNetWmStateRequestsMutateSwiftPolicy() throws {
        server.serverReset()
        windowManager.reset()

        let windowID = windowManager.xwaylandCreated(
            x11WindowID: 0x20002, overrideRedirect: false, wantsKeyboardFocus: true)
        windowManager.xwaylandApplyMetadata(
            windowID: windowID,
            metadata: XwaylandWindowMetadata(
                x11WindowID: 0x20002,
                transientForX11: 0,
                windowTypeMask: 0,
                netStateMask: 0,
                protocolMask: 0,
                pid: 0,
                userTime: 0,
                overrideRedirect: false,
                inputHint: true,
                urgent: false,
                decorationsOff: false
            )
        )

        var plan = windowManager.xwaylandHandleStateRequest(
            XwaylandStateRequest(
                windowID: windowID,
                action: 1,
                stateMask: UInt64(xwaylandNetStateFullscreen)
                    | UInt64(xwaylandNetStateMaximizedVert),
                sourceIndication: 0
            ))
        #expect(plan.handled == true)
        #expect(plan.requestConfigure == true)
        #expect(plan.requestedFullscreen == true)
        #expect(plan.requestedMaximized == true)
        #expect(server.window(id: windowID)?.requestedFullscreen == true)

        plan = windowManager.xwaylandHandleStateRequest(
            XwaylandStateRequest(
                windowID: windowID,
                action: 0,
                stateMask: UInt64(xwaylandNetStateFullscreen),
                sourceIndication: 0
            ))
        #expect(plan.requestedFullscreen == false)
        #expect(server.window(id: windowID)?.requestedFullscreen == false)
        #expect(plan.requestedMaximized == true)

        for maximized in [false, true] {
            plan = windowManager.xwaylandHandleStateRequest(
                XwaylandStateRequest(
                    windowID: windowID,
                    action: 2,
                    stateMask: UInt64(xwaylandNetStateMaximizedHorz),
                    sourceIndication: 0
                ))
            #expect(plan.requestedMaximized == maximized)
            let state = windowManager.xwaylandNetStateSnapshot(windowID: windowID)
            #expect(state.contains(.maximizedVert) == maximized)
            #expect(state.contains(.maximizedHorz) == maximized)
        }
    }

    @MainActor
    @Test func xwaylandFocusPlansCoverICCCMModelsAndOverrideRedirect() throws {
        server.serverReset()
        windowManager.reset()

        let passive = windowManager.xwaylandCreated(
            x11WindowID: 0x30001, overrideRedirect: false, wantsKeyboardFocus: true)
        let locallyActive = windowManager.xwaylandCreated(
            x11WindowID: 0x30002, overrideRedirect: false, wantsKeyboardFocus: true)
        let globallyActive = windowManager.xwaylandCreated(
            x11WindowID: 0x30003, overrideRedirect: false, wantsKeyboardFocus: true)
        let noInput = windowManager.xwaylandCreated(
            x11WindowID: 0x30004, overrideRedirect: false, wantsKeyboardFocus: true)
        let passiveOR = windowManager.xwaylandCreated(
            x11WindowID: 0x30005, overrideRedirect: true, wantsKeyboardFocus: true)

        func apply(
            _ windowID: UInt64, xid: UInt64, input: UInt8, takeFocus: Bool,
            overrideRedirect: UInt8 = 0, types: UInt64 = 0
        ) {
            let metadata = XwaylandWindowMetadata(
                x11WindowID: xid,
                transientForX11: 0,
                windowTypeMask: types,
                netStateMask: 0,
                protocolMask: takeFocus ? UInt32(xwaylandProtocolTakeFocus) : 0,
                pid: 0,
                userTime: 0,
                overrideRedirect: overrideRedirect != 0,
                inputHint: input != 0,
                urgent: false,
                decorationsOff: false
            )
            windowManager.xwaylandApplyMetadata(windowID: windowID, metadata: metadata)
        }

        apply(passive, xid: 0x30001, input: 1, takeFocus: false)
        apply(locallyActive, xid: 0x30002, input: 1, takeFocus: true)
        apply(globallyActive, xid: 0x30003, input: 0, takeFocus: true)
        apply(noInput, xid: 0x30004, input: 0, takeFocus: false)
        apply(
            passiveOR, xid: 0x30005, input: 1, takeFocus: true, overrideRedirect: 1,
            types: UInt64(xwaylandWindowTypeTooltip))

        var focusPlan = windowManager.xwaylandFocusPlan(windowID: passive)
        #expect((focusPlan.actions & UInt32(xwaylandFocusSetInput)) != 0)
        #expect((focusPlan.actions & UInt32(xwaylandFocusTakeFocus)) == 0)

        focusPlan = windowManager.xwaylandFocusPlan(windowID: locallyActive)
        #expect((focusPlan.actions & UInt32(xwaylandFocusSetInput)) != 0)
        #expect((focusPlan.actions & UInt32(xwaylandFocusTakeFocus)) != 0)

        focusPlan = windowManager.xwaylandFocusPlan(windowID: globallyActive)
        #expect((focusPlan.actions & UInt32(xwaylandFocusSetInput)) == 0)
        #expect((focusPlan.actions & UInt32(xwaylandFocusTakeFocus)) != 0)

        focusPlan = windowManager.xwaylandFocusPlan(windowID: noInput)
        #expect(focusPlan.actions == 0)

        focusPlan = windowManager.xwaylandFocusPlan(windowID: passiveOR)
        #expect((focusPlan.actions & UInt32(xwaylandFocusDenied)) != 0)

        focusPlan = windowManager.xwaylandClearFocusPlan()
        #expect((focusPlan.actions & UInt32(xwaylandFocusClear)) != 0)
        #expect(focusPlan.activeX11Window == 0)
    }

    @MainActor
    @Test func xwaylandCloseAndClientListPoliciesComeFromSwift() throws {
        server.serverReset()
        windowManager.reset()

        let managed = windowManager.xwaylandCreated(
            x11WindowID: 0x40001, overrideRedirect: false, wantsKeyboardFocus: true)
        let directDestroy = windowManager.xwaylandCreated(
            x11WindowID: 0x40002, overrideRedirect: false, wantsKeyboardFocus: true)
        let overrideRedirect = windowManager.xwaylandCreated(
            x11WindowID: 0x40003, overrideRedirect: true, wantsKeyboardFocus: true)

        windowManager.xwaylandApplyMetadata(
            windowID: managed,
            metadata: XwaylandWindowMetadata(
                x11WindowID: 0x40001,
                transientForX11: 0,
                windowTypeMask: 0,
                netStateMask: 0,
                protocolMask: UInt32(xwaylandProtocolDeleteWindow),
                pid: 0,
                userTime: 0,
                overrideRedirect: false,
                inputHint: true,
                urgent: false,
                decorationsOff: false
            )
        )

        windowManager.xwaylandApplyMetadata(
            windowID: directDestroy,
            metadata: XwaylandWindowMetadata(
                x11WindowID: 0x40002,
                transientForX11: 0,
                windowTypeMask: 0,
                netStateMask: 0,
                protocolMask: 0,
                pid: 0,
                userTime: 0,
                overrideRedirect: false,
                inputHint: true,
                urgent: false,
                decorationsOff: false
            )
        )

        windowManager.xwaylandApplyMetadata(
            windowID: overrideRedirect,
            metadata: XwaylandWindowMetadata(
                x11WindowID: 0x40003,
                transientForX11: 0,
                windowTypeMask: UInt64(xwaylandWindowTypePopupMenu),
                netStateMask: 0,
                protocolMask: 0,
                pid: 0,
                userTime: 0,
                overrideRedirect: true,
                inputHint: true,
                urgent: false,
                decorationsOff: false
            )
        )

        var closePlan = windowManager.xwaylandClosePlan(windowID: managed)
        #expect(closePlan.action == UInt32(xwaylandCloseDeleteWindow))
        closePlan = windowManager.xwaylandClosePlan(windowID: directDestroy)
        #expect(closePlan.action == UInt32(xwaylandCloseDestroy))

        #expect(windowManager.xwaylandClientListIncludes(windowID: managed) == true)
        #expect(windowManager.xwaylandClientListIncludes(windowID: overrideRedirect) == false)
        #expect(windowManager.xwaylandClientXIDs() == [0x40001, 0x40002])

        var reorders = 0
        windowManager.server.windows.onReorder = { reorders += 1 }
        #expect(windowManager.server.windows.raise(id: managed))
        #expect(windowManager.xwaylandClientXIDs() == [0x40002, 0x40001])
        #expect(windowManager.server.windows.raise(id: managed))
        #expect(reorders == 1)

        // One that does not show is beneath those that do.
        for id in [managed, directDestroy] {
            windowManager.server.window(id: id)?.mapped = true
        }
        windowManager.server.window(id: managed)?.minimized = true
        #expect(windowManager.xwaylandClientXIDs() == [0x40001, 0x40002])
    }
}
