import Glibc
package import CompositorServerTypes
package import NucleusGraphics
package import NucleusRendering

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
    /// When the output presents and when its next frame is composed.
    package var clock: PresentationClock
    /// The cursor the output last accepted, in a frame or on its cursor plane
    /// alone.
    package var cursor: OutputCursor?
    /// The latest commit of the cursor plane alone asked of the output, until
    /// it took it.
    private var askedCursor: (commit: CursorCommitID, image: OutputCursor?)?
    /// The gamma ramp a client controls the output with, which every frame
    /// carries; nil without one.
    package private(set) var gammaRamp: OutputGammaRamp?
    /// The desktop's time, which the clock reads.
    private let time: DesktopTimeSource

    /// The time the clock reads, on `CLOCK_MONOTONIC`: the session's, or a
    /// test's stepped time.
    package func now() -> UInt64 { time.nowNs }

    /// Ask for a frame showing `reasons`, composed at the output's next
    /// repaint deadline.
    package func requestRedraw(_ reasons: RedrawReasons) {
        clock.request(reasons, nowNs: now())
    }

    /// The output is asked to show `image` on its cursor plane alone.
    func cursorAsked(_ commit: CursorCommitID, for image: OutputCursor?) {
        askedCursor = (commit, image)
        clock.cursorAsked(commit)
    }

    /// The output took `commit`, whose flip follows.
    package func cursorSubmitted(_ commit: CursorCommitID) {
        guard let asked = askedCursor, asked.commit == commit else { return }
        askedCursor = nil
        cursor = asked.image
    }

    /// Show the output through `ramp` from its next frame, which this asks
    /// for; nil shows it as it is.
    package func setGammaRamp(_ ramp: OutputGammaRamp?) {
        guard gammaRamp != ramp else { return }
        gammaRamp = ramp
        requestRedraw(.outputChange)
    }

    /// Ask for a frame composed at the first repaint deadline at or after
    /// `nanoseconds`.
    package func wake(atNanoseconds nanoseconds: UInt64) {
        clock.wake(atNs: nanoseconds, nowNs: now())
    }

    /// When the output next latches client content: the repaint deadline of
    /// the first presentation a frame composed from now can make.
    package var nextLatchNs: UInt64 {
        clock.schedule(composingNoEarlierThan: now()).tickNs
    }

    /// Withhold the output from presentation, as across a VT switch.
    package func suspendRedraws() {
        clock.suspend()
    }

    /// Present again, repainting the output.
    package func resumeRedraws() {
        clock.resume(nowNs: now())
    }

    package init(_ state: OutputState, time: DesktopTimeSource) {
        self.id = state.id
        self.state = state
        self.time = time
        self.clock = PresentationClock(refreshNs: state.refreshIntervalNs)
    }

    /// Replace the output's state, retuning its frame clock to the mode.
    package func apply(_ state: OutputState) {
        precondition(state.id == id, "a display's state keeps its id")
        self.state = state
        clock.setRefresh(state.refreshIntervalNs, nowNs: now())
    }

}

/// The time a desktop reads, on `CLOCK_MONOTONIC`: the session's, or a stepped
/// time a virtual output backend advances. The backend owns it, and the layout
/// and every display retain it, so the time outlives anything that reads it.
@MainActor
package final class DesktopTimeSource {
    private var steppedNs: UInt64?

    /// Read `CLOCK_MONOTONIC`.
    package init() {}

    /// Read a time that starts at `startNs` and moves only when advanced.
    package init(steppedFrom startNs: UInt64) {
        steppedNs = startNs
    }

    package var nowNs: UInt64 { steppedNs ?? Self.monotonicNowNs() }

    /// Move a stepped time forward to `nanoseconds`; it never moves back.
    package func advance(toNanoseconds nanoseconds: UInt64) {
        guard let steppedNs else { preconditionFailure("only a stepped time advances") }
        self.steppedNs = max(steppedNs, nanoseconds)
    }

    package static func monotonicNowNs() -> UInt64 {
        var timestamp = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(CLOCK_MONOTONIC, &timestamp)
        return UInt64(timestamp.tv_sec) &* 1_000_000_000 &+ UInt64(timestamp.tv_nsec)
    }
}

@MainActor
package final class DesktopLayout {
    package private(set) var displays: [Display] = []
    package private(set) var primaryOutputID: DisplayID?
    /// The time every display's clock reads: `CLOCK_MONOTONIC` unless the
    /// composition installs its backend's before adding displays.
    package var time = DesktopTimeSource() {
        willSet { precondition(displays.isEmpty, "displays already read the layout's time") }
    }

    package func now() -> UInt64 { time.nowNs }

    package init() {}

    /// Add a display for `state`, which must be enabled. The first display
    /// added becomes primary.
    @discardableResult
    package func addDisplay(_ state: OutputState, primary: Bool = false) -> Display {
        precondition(state.enabled, "a disabled output holds no place in the layout")
        let display = Display(state, time: time)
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
        // Outputs sit at whole points, which is what output management
        // reports and display tools write back.
        return (bounds.maxX.rounded(.up), anchorY)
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
