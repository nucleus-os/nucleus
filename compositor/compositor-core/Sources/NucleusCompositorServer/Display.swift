import Glibc
package import NucleusCompositorServerTypes
import NucleusTypes

package typealias DisplayID = UInt64
package typealias SpaceID = UInt32
package typealias WindowID = UInt64

// Pure-scalar geometry mirrors are the generated wire types themselves. The
// generator emits Wire-prefixed names, so these unprefixed aliases don't
// collide with the wire types. `LogicalRect`'s `maxX`/`maxY` are the only
// relocated conveniences.
package typealias LogicalRect = WireLogicalRect
package typealias RenderRect = WireRenderRect
package typealias PixelSize = WirePixelSize
package typealias UsableArea = WireUsableArea

extension WireLogicalRect {
    package var maxX: Double { x + width }
    package var maxY: Double { y + height }
}

package struct PhysicalRect: Sendable, Equatable {
    package var x: Int32
    package var y: Int32
    package var width: UInt32
    package var height: UInt32
}

// `DisplayMode` is the generated wire type itself. Its refresh field is the
// wire's `refreshMhz` (camelCase of `refresh_mhz`); a display reads its
// rate in its `OutputState`.
package typealias DisplayMode = WireDisplayMode

/// A change to one display's state, as a test drives the layout directly.
package struct DisplayStateChanges: Sendable, Equatable {
    package var enabled: Bool?
    package var primary: Bool?
    package var logicalX: Double?
    package var logicalY: Double?
    package var fractionalScale: Double?
    package var mode: DisplayMode?

    package init() {}
}

package struct OutputRedrawMetrics: Sendable, Equatable {
    package var redrawRequests: UInt64 = 0
    package var coalescedRequests: UInt64 = 0
    /// One counter per `RedrawReasons` bit, indexed by its trailing-zero bit.
    package var coalescedByReason: [UInt64] =
        Array(repeating: 0, count: 8)
    package var sceneAuthorPasses: UInt64 = 0
    package var renderPassesWithoutSubmission: UInt64 = 0
    /// idle, queued, rendering, awaiting-presentation, deferred, suspended.
    package var stateResidenceNs: [UInt64] =
        Array(repeating: 0, count: 6)

    package init() {}
}

@MainActor
package final class Display {
    package let id: DisplayID
    /// The output's applied state, replaced whole by the output topology owner.
    package private(set) var state: OutputState
    package var logicalRect: LogicalRect { state.logicalRect }
    package var pixelSize: PixelSize { state.pixelSize }
    package var scale: UInt32 { state.scale }
    package var fractionalScale: Double { state.fractionalScale }
    package var name: String { state.name }
    /// Per-output frame scheduler (the native Swift owner; the reactor reaches it by
    /// output id through the display-link service).
    package var displayLink: DisplayLink
    package private(set) var redrawState: OutputRedrawState = .idle
    private var redrawStateSinceNs =
        Display.monotonicNowNs()
    private var redrawMetrics = OutputRedrawMetrics()

    /// The `DisplayLink` present id issued for this output's in-flight scanout
    /// (0 = none outstanding). Issued at submit (`noteFrameSubmitted`) and carried
    /// into the presentation report at page-flip completion (`noteFramePresented`),
    /// so the acked id reflects a frame submitted *after* — never before — a state
    /// change like a session-lock blank. The security-sensitive `locked` ack reads
    /// `displayLink.lastAckedPresentID` against a begin-time threshold.
    package var inFlightPresentID: UInt64 = 0

    /// A scanout frame was submitted for this output (KMS atomic commit accepted):
    /// open the submitted-frame range and issue the next present id, held until the
    /// page flip completes.
    package func noteFrameSubmitted() {
        displayLink.beginSubmittedFrame()
        inFlightPresentID = displayLink.nextPresentID()
    }

    /// This output's in-flight scanout page-flipped: fold the present id issued at
    /// submit into the display-link ack, advancing `lastAckedPresentID`.
    package func noteFramePresented(presentationNs: UInt64) {
        displayLink.presented(
            PresentReport(
                source: .drmPageFlip,
                presentationNs: presentationNs,
                presentID: inFlightPresentID == 0 ? nil : inFlightPresentID,
                refreshIntervalNs: displayLink.refreshIntervalNs))
        inFlightPresentID = 0
    }

    package func requestRedraw(_ reasons: RedrawReasons) {
        guard !reasons.isEmpty else { return }
        redrawMetrics.redrawRequests &+= 1
        if !isIdle(redrawState) {
            redrawMetrics.coalescedRequests &+= 1
            for bit in 0..<8
            where reasons.rawValue & (1 << bit) != 0 {
                redrawMetrics.coalescedByReason[bit] &+= 1
            }
        }
        switch redrawState {
        case .idle:
            transition(to: .queued(reasons))
        case .queued(let existing):
            transition(
                to: .queued(existing.union(reasons)))
        case .rendering(let frameBuildID, let pending):
            transition(
                to: .rendering(
                    frameBuildID: frameBuildID,
                    pending: pending.union(reasons)))
        case .awaitingPresentation(let submissionID, let pending):
            transition(
                to: .awaitingPresentation(
                    submissionID: submissionID,
                    pending: pending.union(reasons)))
        case .deferredUntil(let deadline, let existing):
            transition(
                to: .deferredUntil(
                    deadline, existing.union(reasons)))
        case .suspended(let existing):
            transition(
                to: .suspended(existing.union(reasons)))
        }
        displayLink.requestFrame()
    }

    @discardableResult
    package func beginRedraw(frameBuildID: UInt64) -> Bool {
        guard case .queued = redrawState else { return false }
        _ = displayLink.consumeFrameDemand()
        transition(
            to: .rendering(
                frameBuildID: frameBuildID, pending: []))
        return true
    }

    package func redrawSubmitted(submissionID: UInt64) {
        guard case .rendering(_, let pending) = redrawState else { return }
        transition(
            to: .awaitingPresentation(
                submissionID: submissionID, pending: pending))
    }

    package func redrawDidNotSubmit() {
        guard case .rendering(_, let pending) = redrawState else { return }
        redrawMetrics.renderPassesWithoutSubmission &+= 1
        transition(
            to:
                pending.isEmpty ? .idle : .queued(pending))
    }

    package func redrawPresented(submissionID: UInt64) {
        guard
            case .awaitingPresentation(
                let expectedSubmissionID, let pending) = redrawState,
            expectedSubmissionID == submissionID
        else { return }
        transition(
            to:
                pending.isEmpty ? .idle : .queued(pending))
    }

    package func suspendRedraws() {
        let retained: RedrawReasons
        switch redrawState {
        case .queued(let reasons),
            .deferredUntil(_, let reasons),
            .suspended(let reasons):
            retained = reasons
        case .rendering(_, let pending),
            .awaitingPresentation(_, let pending):
            retained = pending
        case .idle:
            retained = []
        }
        transition(to: .suspended(retained))
        displayLink.suspend()
    }

    package func resumeRedraws() {
        let retained: RedrawReasons
        if case .suspended(let reasons) = redrawState {
            retained = reasons
        } else {
            retained = []
        }
        transition(
            to:
                .queued(retained.union(.recovery)))
        displayLink.resetPresentationPhase()
        displayLink.requestFrame()
    }

    package func noteSceneAuthorPass() {
        redrawMetrics.sceneAuthorPasses &+= 1
    }

    package func sampleRedrawMetrics()
        -> OutputRedrawMetrics
    {
        var sample = redrawMetrics
        let now = Self.monotonicNowNs()
        let elapsed = now &- redrawStateSinceNs
        sample.stateResidenceNs[
            stateIndex(redrawState)] &+= elapsed
        return sample
    }

    private func transition(
        to state: OutputRedrawState
    ) {
        let now = Self.monotonicNowNs()
        redrawMetrics.stateResidenceNs[
            stateIndex(redrawState)] &+=
            now &- redrawStateSinceNs
        redrawState = state
        redrawStateSinceNs = now
    }

    private func isIdle(
        _ state: OutputRedrawState
    ) -> Bool {
        if case .idle = state { return true }
        return false
    }

    private func stateIndex(
        _ state: OutputRedrawState
    ) -> Int {
        switch state {
        case .idle: 0
        case .queued: 1
        case .rendering: 2
        case .awaitingPresentation: 3
        case .deferredUntil: 4
        case .suspended: 5
        }
    }

    private static func monotonicNowNs() -> UInt64 {
        var timestamp = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(
            CLOCK_MONOTONIC, &timestamp)
        return UInt64(timestamp.tv_sec)
            &* 1_000_000_000
            &+ UInt64(timestamp.tv_nsec)
    }

    package init(_ state: OutputState) {
        self.id = state.id
        self.state = state
        self.displayLink = DisplayLink(
            refreshIntervalNs: state.refreshIntervalNs, outputTag: state.name)
    }

    /// Replace the output's state, retuning its frame clock to the mode.
    package func apply(_ state: OutputState) {
        precondition(state.id == id, "a display's state keeps its id")
        self.state = state
        displayLink.updateRefreshInterval(state.refreshIntervalNs)
    }
}

@MainActor
package final class DesktopLayout {
    package private(set) var displays: [Display] = []
    package private(set) var primaryOutputID: DisplayID?

    package init() {}

    /// Add a display for `state`, which must be enabled. The first display
    /// added becomes primary.
    @discardableResult
    package func addDisplay(_ state: OutputState, primary: Bool = false) -> Display {
        precondition(state.enabled, "a disabled output holds no place in the layout")
        let display = Display(state)
        displays.append(display)
        if primary || primaryOutputID == nil {
            primaryOutputID = state.id
        }
        return display
    }

    /// The origin a new display takes when nothing places it: to the right of
    /// the desktop, level with the primary display.
    package func automaticPlacement() -> (x: Double, y: Double) {
        guard let bounds = desktopBounds() else { return (0, 0) }
        let anchorY = primaryDisplayID().flatMap { display(id: $0)?.logicalRect.y } ?? bounds.y
        return (bounds.maxX, anchorY)
    }

    @discardableResult
    package func removeDisplay(id: DisplayID) -> Display? {
        guard let index = displays.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = displays.remove(at: index)
        if primaryOutputID == id {
            primaryOutputID = displays.first?.id
        }
        return removed
    }

    package func display(id: DisplayID) -> Display? {
        displays.first { $0.id == id }
    }

    package func primaryDisplayID() -> DisplayID? {
        primaryOutputID ?? displays.first?.id
    }

    package func fallbackDisplayIDForRemoval(_ removedID: DisplayID) -> DisplayID? {
        if let primaryOutputID, primaryOutputID != removedID, display(id: primaryOutputID) != nil {
            return primaryOutputID
        }
        return displays.first { $0.id != removedID }?.id
    }

    package func configureDisplay(id: DisplayID, changes: DisplayStateChanges) -> Bool {
        guard let display = display(id: id) else { return false }
        let before = display.state
        var next = before
        if let enabled = changes.enabled { next.enabled = enabled }
        if let logicalX = changes.logicalX { next.logicalX = logicalX }
        if let logicalY = changes.logicalY { next.logicalY = logicalY }
        if let fractionalScale = changes.fractionalScale {
            next.fractionalScale = max(0.01, fractionalScale)
        }
        if let mode = changes.mode { next.mode = mode }
        display.apply(next)
        let wasPrimary = primaryOutputID == id
        if changes.primary == true {
            primaryOutputID = id
        } else if changes.primary == false, wasPrimary {
            primaryOutputID = displays.first(where: { $0.id != id })?.id ?? id
        }
        return before != display.state || wasPrimary != (primaryOutputID == id)
    }

    package func desktopBounds() -> LogicalRect? {
        guard let first = displays.first else { return nil }
        var minX = first.logicalRect.x
        var minY = first.logicalRect.y
        var maxX = first.logicalRect.maxX
        var maxY = first.logicalRect.maxY
        for display in displays.dropFirst() {
            minX = min(minX, display.logicalRect.x)
            minY = min(minY, display.logicalRect.y)
            maxX = max(maxX, display.logicalRect.maxX)
            maxY = max(maxY, display.logicalRect.maxY)
        }
        return LogicalRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
