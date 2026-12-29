// The public control surface of the compositor's Wayland-runtime module: the narrow set of verbs the
// composition root (the exe's CompositorRuntime / CompositorBringup) drives to bring the router live,
// pump it, author scene frames, and report presentation. These are ordinary Swift calls, NOT C-ABI
// entry points — the genuine process entry is a type-checked `@c` implementation
// in the executable. The router
// graph (RouterHost, NucleusWaylandRouter, the protocol impls) stays internal to this module; this
// facade is the only way in, so the exe never touches the runtime's internals. Every entry runs on
// the compositor's main actor (the loop drives them on that thread) and crosses only Sendable values.

package import FramePlanning
import Glibc
package import CompositorServer
package import CompositorServerTypes
package import CompositorWindowManager
package import CompositorWindowScene
import LinuxPrimitives
package import RenderModel
import WaylandServer
import WaylandProtocolTypes

package struct WaylandRuntimeDiagnostics: Sendable, Equatable {
    package var traceProtocolEffects: Bool

    package init(traceProtocolEffects: Bool = false) {
        self.traceProtocolEffects = traceProtocolEffects
    }
}

@MainActor
package final class WaylandRuntime {
    let host: RouterHost

    /// Build the router graph over `server`, authoring its scene through
    /// `author`. Returns nil when the Wayland display cannot be created.
    package init?(
        server: NucleusCompositorServer,
        windowManager: WindowManager,
        author: WindowSceneAuthor,
        diagnostics: WaylandRuntimeDiagnostics = WaylandRuntimeDiagnostics()
    ) {
        let model = RouterModel(
            server: server, windowManager: windowManager, diagnostics: diagnostics)
        guard let host = RouterHost(model: model, author: author) else { return nil }
        self.host = host
        host.runtime.idle.noteUserInput(atMs: LinuxMonotonicClock.nowNanoseconds() / 1_000_000)
    }

    /// The router graph: every protocol implementation and driver.
    package var routerRuntime: WaylandRouterRuntime { host.runtime }

    /// Destroy every connected Wayland client and hand the memory their images
    /// were copied into back to the renderer, which ends later. Their
    /// resources' destroy handlers reach the whole router graph, so clients
    /// end while it is alive: in the compositor's ordered teardown, and at the
    /// latest when this runtime, the graph's sole owner, is released.
    /// Idempotent.
    package func disconnectClients() {
        host.disconnectClients()
    }

    /// The most one connection and the display have held of each bounded
    /// account since startup, beside its limit.
    package var peakCharges: String { host.peakCharges }

    /// Advertise an enabled output, or apply its new state to the advertised
    /// one: its `wl_output` global, the roles pinned to it, and the scale
    /// advice of the surfaces on it.
    package func applyOutput(_ state: OutputState) {
        host.runtime.applyOutput(state)
    }

    /// Withdraw an output global after emitting surface leaves and cleaning up
    /// output-bound protocol state.
    package func removeOutput(_ outputID: UInt64) {
        host.runtime.removeOutput(outputID)
    }

    /// Emit output-bound teardown while the output remains available to window
    /// migration policy.
    @discardableResult
    package func prepareOutputRemoval(
        _ outputID: UInt64
    ) -> Bool {
        host.runtime.prepareOutputRemoval(outputID)
    }

    /// Withdraw the prepared output global after window/focus migration.
    package func finishOutputRemoval(
        _ outputID: UInt64
    ) {
        host.runtime.finishOutputRemoval(
            outputID)
    }

    /// Add the listen socket and export WAYLAND_DISPLAY/XDG_SESSION_TYPE. Returns true on success.
    /// (Xwayland's parent socket fd is adopted directly through `router.display.createManagedClient(fd:)`.)
    package func addSocket() -> Bool {
        let runtime = host.runtime
        let name: String
        if let configured = unsafe getenv("WAYLAND_DISPLAY"),
            unsafe configured.pointee != 0
        {
            name = unsafe String(cString: configured)
            guard runtime.router.display.addSocket(named: name) else {
                return false
            }
        } else {
            guard let automatic = runtime.router.display.addSocketAuto() else {
                return false
            }
            name = automatic
        }
        unsafe setenv("WAYLAND_DISPLAY", name, 1)
        unsafe setenv("XDG_SESSION_TYPE", "wayland", 1)
        return true
    }

    // MARK: - Event loop

    /// The router's aggregate event-loop epoll fd, for the reactor's one multishot poll registration
    /// (the `wayland_loop` token). -1 before the router exists.
    package func eventLoopFd() -> Int32 {
        host.runtime.router.eventLoopFd
    }

    package func configureCopyWorkers(_ count: Int) {
        host.runtime.router.display.configureCopyWorkers(count)
    }

    /// Free one slot of renderer staging set aside when that ends before the
    /// renderer's next frame starts, `nextFrameIn` from now; nil when no
    /// frame is due.
    package func releaseRetiredStorage(nextFrameIn: Duration?) {
        host.runtime.router.display.releaseRetiredStorage(nextFrameIn: nextFrameIn)
    }

    /// Service a bounded round of ready sources. The host flushes once
    /// after the rest of this batch's content changes are visible. The
    /// displays hear at once of a cursor that a client changed or a lock took
    /// away.
    package func dispatch(until deadline: ContinuousClock.Instant) {
        defer { host.server.settleCursor() }
        host.runtime.router.display.dispatch(until: deadline)
        host.server.drainChanges()
    }

    package func flushClients(until deadline: ContinuousClock.Instant) {
        host.runtime.router.display.flushClients(until: deadline)
    }

    /// Run one input device's event as a libinput event arrives: through the
    /// shortcut tap, the pointer and keyboard model, and delivery, closing
    /// the pointer frame it belongs to when `pointerFrame` is set. The displays
    /// then show where it left the cursor.
    package func dispatchInputEvent(_ record: WireEventRecord, pointerFrame: Bool) {
        guard let input = host.input else { return }
        defer { host.server.settleCursor() }
        guard input.dispatchHID(record) else { return }
        if pointerFrame { input.deliverPointerFrame() }
    }

    /// Adopt the supervisor-issued Wayland endpoint for the current shell
    /// generation. Synthetic-input globals are visible only on this exact
    /// managed client connection.
    package func installTrustedSyntheticInputClient(
        fileDescriptor: Int32
    ) -> Bool {
        host.installTrustedSyntheticInputClient(
            fileDescriptor: fileDescriptor)
    }

    package func revokeTrustedSyntheticInputClient() {
        host.revokeTrustedSyntheticInputClient()
    }

    /// Run a deferred keybind action that arrived from outside the input path.
    ///
    /// The control socket routes through here rather than duplicating the
    /// executor, so a command and a chord perform the same work — including
    /// the parts that depend on keyboard focus, which is why this cannot be a
    /// pure function over the action alone.
    /// Install the owner that applies display configurations arriving over
    /// wlr-output-management.
    package func installOutputManagementDelegate(
        _ delegate: any OutputManagementDelegate
    ) {
        host.runtime.outputManagement.delegate = delegate
    }

    /// Publish every connected output, enabled or not, as an
    /// output-management head. Called whenever output topology or state
    /// changes, which is also what invalidates outstanding configurations.
    package func publishOutputHeads(_ heads: [OutputState]) {
        host.runtime.outputManagement.publish(heads)
    }

    /// Whether the window mapped and its open animation has not started yet,
    /// so no frame has shown it.
    package func isOpening(_ id: WindowID) -> Bool {
        host.runtime.feeder.isOpening(id)
    }

    /// The scale the surface with `surfaceObjectId` is asked to draw at, and
    /// the scale its client draws at, nil before it shows content.
    package func scales(surfaceObjectId: UInt32) -> (preferred: Double, drawn: Double?)? {
        guard let surface = host.runtime.compositor.surface(id: surfaceObjectId) else {
            return nil
        }
        return (surface.preferredScale, surface.drawnScale)
    }

    /// The process of the Wayland client whose surface has `surfaceObjectId`:
    /// the application for a Wayland window, Xwayland for an X11 one.
    package func clientProcessID(surfaceObjectId: UInt32) -> Int32? {
        let runtime = host.runtime
        guard
            let client = runtime.compositor.surface(id: surfaceObjectId)?
                .protocolResource?.clientID
        else { return nil }
        return runtime.router.display.processID(of: client)
    }

    /// Bring the window with model id `windowID` to the front and give it
    /// the keyboard, restoring it first when it is minimized. False when no
    /// mapped window has the id.
    package func activateWindow(_ windowID: UInt64) -> Bool {
        let driver = host.runtime.windowDriver
        guard let window = host.runtime.model.server.window(id: windowID), window.mapped
        else { return false }
        driver.foreignActivate(windowID: window.id)
        return true
    }

    package func executeDeferredAction(
        kind: UInt8,
        configurationIndex: UInt32 = .max,
        value: UInt32
    ) {
        host.input?.executeDeferredAction(
            action: kind,
            configurationIndex: configurationIndex,
            value: value)
    }

    /// The next protocol idle deadline in the monotonic clock domain. A nil
    /// deadline contributes no wakeup to the compositor loop.
    package func nextIdleDeadlineNs() -> UInt64? {
        guard let milliseconds = host.runtime.idle.nextDeadlineMs
        else { return nil }
        let result = milliseconds.multipliedReportingOverflow(by: 1_000_000)
        return result.overflow ? UInt64.max : result.partialValue
    }

    /// `isHeldByRequest` is whether an application asked outside Wayland for
    /// the display to stay on. As with an inhibitor's window, nothing holds it
    /// on from behind the lock.
    package func idleTick(nowNs: UInt64, isHeldByRequest: Bool) {
        host.runtime.idle.isHeldByRequest = isHeldByRequest && !isSessionLocked
        host.runtime.idle.idleTick(nowMs: nowNs / 1_000_000)
    }

    package func noteUserInput(nowNs: UInt64) {
        host.runtime.idle.noteUserInput(
            atMs: nowNs / 1_000_000)
    }

    // MARK: - Per-frame authoring + presentation

    /// The latch, at `nowNs`, ahead of composing the outputs in `targets`,
    /// each aimed at its presentation: every queued content update and
    /// layout transaction that is ready applies, so what it changes shows in
    /// the same publication, and the scene feeder publishes everything that
    /// changed since the last latch. Animation runs in the renderer from
    /// there; nothing here re-authors a window per frame.
    package func latchScene(nowNs: UInt64, targets: [UInt64: UInt64]) {
        host.runtime.latchScene(nowNs: nowNs, targets: targets)
    }

    /// The outputs composing at the latch at `nowNs` sampled their frames:
    /// release the content updates the latch held for the next frame.
    package func finishContentLatch(nowNs: UInt64, targets: [UInt64: UInt64]) {
        host.runtime.finishContentLatch(nowNs: nowNs, targets: targets)
    }

    /// Releases held content updates that became ready between latches:
    /// those whose buffers finished rendering, and those of surfaces no
    /// output shows, whose `wp_fifo_v1` barrier clears once a second and
    /// whose timestamp applies when its time comes.
    package func serviceContentUpdates(nowNs: UInt64) {
        host.runtime.compositor.serviceContentUpdates(nowNs: nowNs)
    }

    /// The descriptors that turn readable when a queued content update's
    /// buffers finish rendering; the loop services content updates when one
    /// does.
    package var bufferReadinessDescriptors: [Int32] {
        host.runtime.compositor.bufferReadinessDescriptors
    }

    /// Arm every output for the latches content and layout state want: each
    /// queued content update's, and the waiting layout transactions'
    /// timeouts.
    package func armLatches() {
        host.runtime.compositor.armLatches()
    }

    /// When a surface no output shows next releases a content update, nil
    /// when none waits.
    package func nextContentDeadlineNs() -> UInt64? {
        host.runtime.compositor.nextContentDeadlineNs
    }

    package func choosePacingOutputs(tree: LayerTree, lock: [UInt64: Set<ContextID>]?) {
        host.runtime.compositor.choosePacingOutputs(tree: tree, lock: lock)
    }

    /// Freeze what the frame about to be requested for `outputID` shows.
    /// Its reply hands the latch back to one of the `note` calls below.
    package func latchFrame(outputID: UInt64) -> LatchedFrame {
        host.runtime.compositor.latchFrame(
            outputID: outputID,
            shownRootSurfaceIDs: host.runtime.feeder.shownRootSurfaceIDs(outputID: outputID),
            lockGeneration: host.model.sessionLockGate.activeGeneration,
            windows: host.runtime.feeder.shownWindows())
    }

    package func nextCallbackNs(outputs: Set<UInt64>?) -> UInt64? {
        host.runtime.compositor.nextCallbackNs(outputs: outputs)
    }

    package func serviceCallbacks(nowNs: UInt64, outputs: Set<UInt64>?) {
        host.runtime.compositor.serviceCallbacks(nowNs: nowNs, outputs: outputs)
    }

    /// The display accepted the frame that latched `latched`, as `submissionID`
    /// on the binding `outputGeneration`. Its commits are the ones the latch
    /// holds, whatever the clients and the session lock did while it was
    /// composed.
    package func noteSubmitted(
        _ latched: LatchedFrame,
        outputGeneration: UInt64,
        submissionID: UInt64,
        contributions: [FrameContribution], clientDriven: Bool
    ) {
        if contributions.first?.path != .direct {
            host.model.sessionLockGate.submitted(
                outputID: latched.outputID, binding: outputGeneration, submission: submissionID,
                lockGeneration: latched.lockGeneration)
        }
        host.runtime.compositor.submitFrame(
            latched,
            outputGeneration: outputGeneration,
            submissionID: submissionID,
            contributions: contributions,
            clientDriven: clientDriven)
        host.runtime.hitTester.shown.submit(
            latched.windows,
            as: SubmittedFrameKey(
                outputID: latched.outputID, outputGeneration: outputGeneration,
                submissionID: submissionID))
    }

    /// The output already showed what the frame that latched `latched` would
    /// have. It answers its callbacks as if it had presented at `targetNs`.
    package func noteUnchanged(_ latched: LatchedFrame, targetNs: UInt64) {
        host.runtime.compositor.estimateCallbacks(latched, targetNs: targetNs)
        if host.runtime.hitTester.shown.unchanged(latched.windows, on: latched.outputID) {
            host.input?.shownWindowsChanged()
        }
    }

    /// The frame that latched `latched` was not shown: what it held waits for
    /// the next.
    package func noteNotShown(_ latched: LatchedFrame) {
        host.runtime.compositor.releaseFrame(latched)
    }

    /// A reply named the copies its frame took; see `FrameCopyScheduler.noteTaken`.
    package func noteTaken(
        _ copies: RenderTakenCopies, outputID: UInt64, submissionID: UInt64?, directScanout: Bool
    ) {
        host.runtime.frameCopies.noteTaken(
            copies, outputID: outputID, submissionID: submissionID, directScanout: directScanout)
    }

    /// Copy `request.outputID`'s next frame; see `FrameCopyScheduler.copy`.
    @discardableResult
    package func copyFrame(
        _ request: RenderFrameCopy,
        taken: (@MainActor () -> Void)? = nil,
        completion: @escaping @MainActor (DeliveredFrameCopy?) -> Void
    ) -> UInt64? {
        host.runtime.frameCopies.copy(request, taken: taken, completion: completion)
    }

    /// Drop the frame copy `id`; see `FrameCopyScheduler.cancel`.
    package func cancelFrameCopy(_ id: UInt64) {
        host.runtime.frameCopies.cancel(id)
    }

    static func presentationFlags(
        variableRefresh: Bool, hardwareFlip: Bool
    ) -> WpPresentationFeedbackKind {
        var flags: WpPresentationFeedbackKind = [.vsync]
        // A DRM flip signals completion. Its timestamp can come from a
        // software clock at event delivery, so the flip alone cannot
        // establish the hardware measurement required by hw_clock.
        if hardwareFlip { flags.insert(.hwCompletion) }
        if !variableRefresh { flags.insert(.fixedRate) }
        return flags
    }

    /// Complete the immutable record matching this binding generation and
    /// submission. A stale flip has no record and therefore completes nothing.
    package func notePresented(
        _ outputId: UInt64,
        _ outputGeneration: UInt64,
        _ submissionID: UInt64,
        _ presentationNs: UInt64,
        _ refreshNs: UInt32,
        _ sequence: UInt64,
        refreshCount: UInt64?,
        variableRefresh: Bool, hardwareFlip: Bool
    ) {
        host.model.sessionLockGate.finish(
            outputID: outputId, binding: outputGeneration, submission: submissionID, presented: true
        )
        host.runtime.sessionLockDriver.acknowledgeIfCovered()
        let flags = Self.presentationFlags(
            variableRefresh: variableRefresh, hardwareFlip: hardwareFlip)
        host.runtime.compositor.presentSubmittedFrame(
            outputID: outputId,
            outputGeneration: outputGeneration,
            submissionID: submissionID,
            timestampNs: presentationNs,
            refreshNs: refreshNs,
            sequence: refreshCount ?? 0,
            flags: flags.rawValue, variableRefresh: variableRefresh)
        host.runtime.frameCopies.notePresented(
            outputID: outputId, submissionID: submissionID, presentationNs: presentationNs,
            sequence: sequence)
        if host.runtime.hitTester.shown.present(
            SubmittedFrameKey(
                outputID: outputId, outputGeneration: outputGeneration,
                submissionID: submissionID))
        {
            host.input?.shownWindowsChanged()
        }
    }

    package func discardSubmitted(
        outputID: UInt64,
        outputGeneration: UInt64,
        submissionID: UInt64
    ) {
        host.model.sessionLockGate.finish(
            outputID: outputID, binding: outputGeneration, submission: submissionID,
            presented: false)
        host.runtime.compositor.discardSubmittedFrames(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID)
        host.runtime.frameCopies.noteDiscarded(outputID: outputID, submissionID: submissionID)
        host.runtime.hitTester.shown.discard(
            SubmittedFrameKey(
                outputID: outputID, outputGeneration: outputGeneration,
                submissionID: submissionID))
    }

    /// The cursor plane alone flipped on `outputID`: captures that draw the
    /// cursor and wait for a change take the output's next frame.
    package func noteCursorPresented(outputID: UInt64) {
        host.runtime.frameCopies.cursorMoved(on: outputID)
    }

    package func latchCaptureCursor(outputID: UInt64) {
        host.runtime.frameCopies.refreshCursor(on: outputID)
    }

    // MARK: - Session lock (the security gate)

    /// Whether the session is locked, whether or not its locker still runs.
    package var isSessionLocked: Bool { host.model.sessionLockGate.isActive() }

    /// Lock a session whose locker is gone. Its outputs stay blank until a
    /// client takes the lock over, and only that client can unlock it.
    package func lockSession() {
        _ = host.runtime.sessionLockDriver.sessionLockBegin()
    }

    package func appliedOutputBindings(_ bindings: [UInt64: UInt64]) {
        host.runtime.compositor.applyPacingBindings(bindings)
        host.model.sessionLockGate.applyBindings(bindings)
        host.runtime.hitTester.apply(bindings)
        host.runtime.sessionLockDriver.acknowledgeIfCovered()
    }

    package func invalidateLockCoverage() {
        host.runtime.compositor.applyPacingBindings([:])
        host.model.sessionLockGate.invalidateCoverage()
    }

    /// The GPU at `place` in the server's `renderDevices` joined, holding
    /// nothing any client committed before: give it every surface's newest
    /// image that every GPU reads. Each feedback names it from the next frame
    /// on where its outputs show the feedback's surface.
    package func rendererJoined(_ place: Int) {
        host.runtime.windowDriver.sceneDriver.rendererJoined(place)
    }

    /// The session-lock composition the render core enforces this frame: per output, the layer-context
    /// ids of the mapped ext-session-lock surfaces to composite over the opaque ground. `nil` when no
    /// lock is active (the render core composes normally); a locked output with no lock surface yet
    /// maps to an empty set (fully blank). Recomputed each frame from the authoritative window model.
    package func sessionLockComposition() -> [UInt64: Set<ContextID>]? {
        guard host.model.sessionLockGate.isActive() else { return nil }
        let feeder = host.runtime.feeder
        var perOutput: [UInt64: Set<ContextID>] = [:]
        for display in host.server.layout.displays {
            perOutput[display.id] = Set(
                feeder.lockSurfaceContexts(outputID: display.id).map { ContextID(raw: $0) })
        }
        return perOutput
    }
}
