package import NucleusLayers

internal import struct NucleusCompositorServerTypes.WireChromeInsets

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif

package enum WindowSource: UInt32, Sendable {
    case xdg = 1
    case xwayland = 2
    case layerShell = 3
    /// An ext-session-lock surface: an output-sized, compositor-positioned
    /// surface shown only while the session is locked. Excluded from normal
    /// window management (not tiled, not in workspaces, not in the taskbar);
    /// the lock presentation/input gate composites and routes input to it.
    case lock = 4
}

package enum WindowMapState: Sendable {
    case unmapped
    case mapped
    case closing
}

package struct WindowRect: Sendable, Equatable {
    package var x: Double
    package var y: Double
    package var width: UInt32
    package var height: UInt32

    package init(x: Double = 0, y: Double = 0, width: UInt32 = 1, height: UInt32 = 1) {
        self.x = x
        self.y = y
        self.width = max(1, width)
        self.height = max(1, height)
    }
}

package enum FullscreenTarget: Sendable, Equatable {
    case automatic
    case output(DisplayID)
}

package struct WindowPendingConfigure: Sendable, Equatable {
    package var serial: UInt32
    package var rect: WindowRect
    package var activeMaximized: Bool
    package var activeFullscreen: Bool
    package var resizing: Bool
    package var specialOutputID: DisplayID?
    package var layoutTransitionID: UInt64
    package var slotGeneration: UInt64

    package init(
        serial: UInt32,
        rect: WindowRect,
        activeMaximized: Bool,
        activeFullscreen: Bool,
        resizing: Bool,
        specialOutputID: DisplayID?,
        layoutTransitionID: UInt64,
        slotGeneration: UInt64
    ) {
        self.serial = serial
        self.rect = rect
        self.activeMaximized = activeMaximized
        self.activeFullscreen = activeFullscreen
        self.resizing = resizing
        self.specialOutputID = specialOutputID
        self.layoutTransitionID = layoutTransitionID
        self.slotGeneration = slotGeneration
    }
}

package struct WindowProtocolState: Sendable {
    package private(set) var pendingConfigures: [WindowPendingConfigure] = []
    private var nextSlotGeneration: UInt64 = 1

    package init() {}

    package var latest: WindowPendingConfigure? { pendingConfigures.last }
    package var hasPending: Bool { !pendingConfigures.isEmpty }

    package mutating func allocateSlotGeneration() -> UInt64 {
        let generation = nextSlotGeneration
        nextSlotGeneration &+= 1
        if nextSlotGeneration == 0 { nextSlotGeneration = 1 }
        return generation
    }

    package mutating func queueConfigure(
        rect: WindowRect,
        activeMaximized: Bool,
        activeFullscreen: Bool,
        resizing: Bool,
        specialOutputID: DisplayID?,
        layoutTransitionID: UInt64,
        serial: UInt32
    ) -> UInt64 {
        let generation = allocateSlotGeneration()
        pendingConfigures.append(
            WindowPendingConfigure(
                serial: serial,
                rect: rect,
                activeMaximized: activeMaximized,
                activeFullscreen: activeFullscreen,
                resizing: resizing,
                specialOutputID: specialOutputID,
                layoutTransitionID: layoutTransitionID,
                slotGeneration: generation
            ))
        return generation
    }

    package func configure(forAckSerial ackedSerial: UInt32) -> WindowPendingConfigure? {
        pendingConfigures.last { ackedSerial >= $0.serial }
    }

    package mutating func consumeAcked(_ ackedSerial: UInt32) -> WindowPendingConfigure? {
        var latestIndex: Int?
        for (index, configure) in pendingConfigures.enumerated() {
            if ackedSerial >= configure.serial {
                latestIndex = index
            } else {
                break
            }
        }
        guard let index = latestIndex else { return nil }
        let applied = pendingConfigures[index]
        pendingConfigures.removeFirst(index + 1)
        return applied
    }

    package mutating func mutatePendingConfigures(_ body: (inout WindowPendingConfigure) -> Void) {
        for index in pendingConfigures.indices {
            body(&pendingConfigures[index])
        }
    }
}

package struct WindowPolicyState: Sendable, Equatable {
    package var x: Double = 0
    package var y: Double = 0
    package var layoutWidth: UInt32 = 0
    package var layoutHeight: UInt32 = 0

    package func currentRect(size: RenderSize) -> WindowRect {
        WindowRect(
            x: x,
            y: y,
            width: UInt32(max(1, size.w.rounded(.up))),
            height: UInt32(max(1, size.h.rounded(.up)))
        )
    }

    package mutating func setLayoutRect(_ rect: WindowRect) {
        x = rect.x
        y = rect.y
        layoutWidth = rect.width
        layoutHeight = rect.height
    }

    /// Update only the layout position, leaving the size to be set by the
    /// window's actual committed geometry. Used when accepting a configure: the
    /// compositor controls placement, but the client owns its size — a window
    /// that doesn't honor the configured size (e.g. a fixed-size dialog) must
    /// keep its real committed size, not the size we asked it to be.
    package mutating func setLayoutPosition(_ px: Double, _ py: Double) {
        x = px
        y = py
    }
}

package struct RenderSize: Sendable, Equatable {
    package var w: Double
    package var h: Double

    package init(w: Double, h: Double) {
        self.w = w
        self.h = h
    }
}

package struct TileEdges: Sendable, Equatable {
    package var left: Bool = false
    package var right: Bool = false
    package var top: Bool = false
    package var bottom: Bool = false

    package init(left: Bool = false, right: Bool = false, top: Bool = false, bottom: Bool = false) {
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }
}

/// The client content's offset within the window slot — the negated xdg
/// window-geometry origin. GTK/Chrome wrap the visible window in invisible
/// buffer margins (even under server decorations); shifting the backing by this
/// aligns the visible geometry sub-rect with the content viewport. Zero when the
/// whole buffer is the content.
package struct WindowContentOffset: Sendable, Equatable {
    package var x: Double
    package var y: Double

    package init(x: Double = 0, y: Double = 0) {
        self.x = x
        self.y = y
    }
}

/// A window rectangle in continuous logical coordinates — a model frame or the
/// extent a motion sweeps — distinct from the integer-extent `WindowRect`.
package struct PresentationRect: Sendable, Equatable {
    package var x: Double
    package var y: Double
    package var w: Double
    package var h: Double

    package init(x: Double = 0, y: Double = 0, w: Double = 0, h: Double = 0) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

/// Sub-pixel rect equality (logical px). The redundant-target guard for the
/// tiling spring.
extension PresentationRect {
    /// The smallest rect containing both.
    package func union(_ other: PresentationRect) -> PresentationRect {
        let minX = min(x, other.x)
        let minY = min(y, other.y)
        let maxX = max(x + w, other.x + other.w)
        let maxY = max(y + h, other.y + other.h)
        return PresentationRect(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
    }
}

package func renderRectsNearlyEqual(_ a: PresentationRect, _ b: PresentationRect) -> Bool {
    abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01 && abs(a.w - b.w) < 0.01 && abs(a.h - b.h) < 0.01
}

/// Compositor-owned presentation timing for the tiling spring and closing fade.
package enum PresentationTiming {
    /// The tiling spring: critically damped at 26 rad/s, which settles a
    /// typical move in about a quarter second. The scene author runs it as
    /// layer springs that every output evaluates at its own target.
    package static let tileSpringMass: Float = 1
    package static let tileSpringStiffness: Float = 676
    package static let tileSpringDamping: Float = 52
    /// How close (logical px) the client's committed size must be to the final tile
    /// to count as settled — else the published presented/base scale renders soft.
    package static let tileSettleEps: Double = 1.0
    /// After motion comes to rest, how long (seconds) to wait for an unresponsive
    /// client's final buffer before settling on whatever size it last committed.
    package static let tileSettleGraceSeconds: Double = 0.5
    /// Duration of the compositor-owned closing fade.
    package static let closingFadeSeconds: Double = 0.18
}

/// One tiling action. The model frame moves to `finalRect` at once; the scene
/// author eases every window layer there with the tiling spring, continuing
/// from whatever an interrupted motion presented, and the client is asked for
/// the final size while its buffer scales onto the eased frame.
package struct TileMotion: Sendable, Equatable {
    package let generation: UInt64
    package let finalRect: PresentationRect
    /// The slot generation when the motion began. The slot advances when the client
    /// commits an acked configure, so `currentSlotGeneration` moving past this means
    /// the client has committed a buffer in response to the tile.
    package let startSlotGeneration: UInt64
    /// Everything the window's layers may cover while easing: the union of the
    /// frames of every motion this one interrupted, and its target. Output
    /// membership and frame-callback visibility read it, since the presented
    /// frame lives only in the renderer.
    package let extent: PresentationRect
    /// Whether the scene has authored the springs toward `finalRect`.
    package var authored = false
    /// Whether the springs have presented their last frame.
    package var rested = false
    /// The first frame target after the springs rested.
    package var restedAtNs: UInt64?
}

package struct WindowTileCrossfade: Sendable, Equatable {
    package let generation: UInt64
    package let snapshotHandle: UInt64

    package init(generation: UInt64, snapshotHandle: UInt64) {
        self.generation = generation
        self.snapshotHandle = snapshotHandle
    }
}

package struct WindowClosingFade: Sendable, Equatable {
    package let generation: UInt64
    package let snapshotHandle: UInt64
    package let frozenRect: PresentationRect
    /// Whether the scene has authored the fade.
    package var authored = false
    /// Whether the fade has presented its last frame.
    package var finished = false
    package var destroyWindowOnCompletion: Bool

    package init(
        generation: UInt64,
        snapshotHandle: UInt64,
        frozenRect: PresentationRect,
        destroyWindowOnCompletion: Bool = false
    ) {
        self.generation = generation
        self.snapshotHandle = snapshotHandle
        self.frozenRect = frozenRect
        self.destroyWindowOnCompletion = destroyWindowOnCompletion
    }
}

package enum WindowPresentationTransition: Sendable, Equatable {
    case tile(WindowTileCrossfade)
    case closing(WindowClosingFade)

    package var generation: UInt64 {
        switch self {
        case .tile(let state): state.generation
        case .closing(let state): state.generation
        }
    }

    package var snapshotHandle: UInt64 {
        switch self {
        case .tile(let state): state.snapshotHandle
        case .closing(let state): state.snapshotHandle
        }
    }
}

/// The resource obligation returned exactly once when a presentation transition
/// is replaced, cancelled, or completed.
package struct WindowTransitionRetirement: Sendable, Equatable {
    package let generation: UInt64
    package let snapshotHandle: UInt64
    package let wasClosing: Bool
    package let destroyWindow: Bool

    package init(
        generation: UInt64,
        snapshotHandle: UInt64,
        wasClosing: Bool,
        destroyWindow: Bool
    ) {
        self.generation = generation
        self.snapshotHandle = snapshotHandle
        self.wasClosing = wasClosing
        self.destroyWindow = destroyWindow
    }
}

/// The compositor-owned presentation state for one window: its model frame (where
/// the window is, and what input, membership, and the scene author read), the tile
/// motion easing its layers there, and the snapshot-backed transition. The model
/// frame leads what is on glass while a motion runs, as a Core Animation layer's
/// model leads its presentation.
package struct WindowPresentationActor: Sendable {
    package var initialized: Bool = false
    package var mapState: WindowMapState = .unmapped
    /// The model frame.
    package var modelRect: PresentationRect = .init()
    /// The tiling motion in flight, or nil when settled or snapped.
    package var tileMotion: TileMotion?
    /// Last configure slot that reached the latch/ack path.
    package var latestLatchedSlotGeneration: UInt64 = 0
    /// Current presentation target slot; may lead the latched slot.
    package var currentSlotGeneration: UInt64 = 0
    /// The single snapshot-backed transition. Tile crossfade and closing fade are
    /// mutually exclusive, so supersession has one generation and one retirement
    /// obligation.
    package private(set) var transition: WindowPresentationTransition?
    private var nextTransitionGeneration: UInt64 = 1
    private var nextMotionGeneration: UInt64 = 1

    package init() {}

    package mutating func ensureInitialized(fallback: PresentationRect) {
        if initialized { return }
        initialized = true
        modelRect = fallback
    }

    package mutating func snapTo(_ rect: PresentationRect, slotGeneration: UInt64) {
        initialized = true
        modelRect = rect
        currentSlotGeneration = slotGeneration
        tileMotion = nil
    }

    /// Move the model frame to `finalRect` and begin a tiling motion toward it.
    package mutating func beginTileMotion(finalRect: PresentationRect, slotGeneration: UInt64) {
        ensureInitialized(fallback: finalRect)
        let swept = (tileMotion?.extent ?? modelRect).union(finalRect)
        currentSlotGeneration = slotGeneration
        modelRect = finalRect
        tileMotion = TileMotion(
            generation: nextMotionGeneration,
            finalRect: finalRect,
            startSlotGeneration: slotGeneration,
            extent: swept)
        nextMotionGeneration &+= 1
    }

    /// The springs of motion `generation` presented their last frame. A
    /// superseded motion's report is ignored.
    package mutating func noteTileMotionRested(generation: UInt64) {
        guard var motion = tileMotion, motion.generation == generation else { return }
        motion.rested = true
        tileMotion = motion
    }

    /// What the window's layers may cover: the motion's extent while one is in
    /// flight, else the model frame.
    package func sceneExtent() -> PresentationRect {
        tileMotion?.extent ?? modelRect
    }

    /// Finish a tile motion, landing the model frame on `settleRect`.
    package mutating func settleTileMotion(_ settleRect: PresentationRect) {
        guard tileMotion != nil else { return }
        modelRect = settleRect
        tileMotion = nil
    }

    /// Drop an in-flight tile motion. Used on unmap/close so a closing window does
    /// not keep settling its frame.
    package mutating func cancelTileMotion() {
        tileMotion = nil
    }

    package func hasActiveTileMotion() -> Bool { tileMotion != nil }

    /// Whether a tile motion is already in flight toward (approximately) `rect`.
    /// A redundant re-present for the same target must NOT restart the motion.
    package func tileMotionTargetsRect(_ rect: PresentationRect) -> Bool {
        guard let motion = tileMotion else { return false }
        return renderRectsNearlyEqual(motion.finalRect, rect)
    }

    package func targetMatches(_ rect: PresentationRect) -> Bool {
        renderRectsNearlyEqual(modelRect, rect)
    }

    @discardableResult
    package mutating func installTileCrossfade(
        snapshotHandle: UInt64
    ) -> (generation: UInt64, replaced: WindowTransitionRetirement?) {
        let replaced = takeTransition()
        let generation = allocateTransitionGeneration()
        transition = .tile(
            WindowTileCrossfade(
                generation: generation,
                snapshotHandle: snapshotHandle))
        mapState = .mapped
        return (generation, replaced)
    }

    @discardableResult
    package mutating func installClosingFade(
        snapshotHandle: UInt64,
        frozenRect: PresentationRect,
        destroyWindowOnCompletion: Bool
    ) -> (generation: UInt64, replaced: WindowTransitionRetirement?) {
        let replaced = takeTransition()
        let generation = allocateTransitionGeneration()
        transition = .closing(
            WindowClosingFade(
                generation: generation,
                snapshotHandle: snapshotHandle,
                frozenRect: frozenRect,
                destroyWindowOnCompletion: destroyWindowOnCompletion))
        modelRect = frozenRect
        initialized = true
        tileMotion = nil
        mapState = .closing
        return (generation, replaced)
    }

    /// Preserve an already-captured close while upgrading an unmap into permanent
    /// window destruction. No new generation or capture is needed.
    package mutating func requireWindowDestructionAfterClosing() {
        guard case .closing(var state) = transition else { return }
        state.destroyWindowOnCompletion = true
        transition = .closing(state)
    }

    /// The closing fade the scene has yet to author, by generation.
    package func unauthoredClosingFade() -> UInt64? {
        guard case .closing(let state) = transition, !state.authored else { return nil }
        return state.generation
    }

    package mutating func markClosingFadeAuthored() {
        guard case .closing(var state) = transition else { return }
        state.authored = true
        transition = .closing(state)
    }

    /// The fade of transition `generation` presented its last frame. A
    /// superseded fade's report is ignored.
    package mutating func noteClosingFadeFinished(generation: UInt64) {
        guard case .closing(var state) = transition, state.generation == generation else { return }
        state.finished = true
        transition = .closing(state)
    }

    package func closingFadeFinished() -> Bool {
        guard case .closing(let state) = transition else { return false }
        return state.finished
    }

    /// The model opacity of the window: zero once a close begins fading it.
    package func closingOpacity() -> Double {
        hasClosingFade() ? 0 : 1
    }

    package func transitionGeneration() -> UInt64? {
        transition?.generation
    }

    package func hasClosingFade() -> Bool {
        if case .closing = transition { return true }
        return false
    }

    /// Take only the expected generation. A late completion from a superseded
    /// transition therefore cannot retire the replacement's resource.
    package mutating func takeTransition(
        generation expectedGeneration: UInt64? = nil
    ) -> WindowTransitionRetirement? {
        guard let transition else { return nil }
        if let expectedGeneration, transition.generation != expectedGeneration {
            return nil
        }
        self.transition = nil
        switch transition {
        case .tile(let state):
            return WindowTransitionRetirement(
                generation: state.generation,
                snapshotHandle: state.snapshotHandle,
                wasClosing: false,
                destroyWindow: false)
        case .closing(let state):
            mapState = .unmapped
            return WindowTransitionRetirement(
                generation: state.generation,
                snapshotHandle: state.snapshotHandle,
                wasClosing: true,
                destroyWindow: state.destroyWindowOnCompletion)
        }
    }

    private mutating func allocateTransitionGeneration() -> UInt64 {
        let generation = nextTransitionGeneration
        nextTransitionGeneration &+= 1
        if nextTransitionGeneration == 0 {
            nextTransitionGeneration = 1
        }
        return generation
    }
}

@MainActor
package final class Window {
    package let id: WindowID
    package var source: WindowSource
    /// The compositor-stable identity of the window's backing `wl_surface` on the
    /// live Wayland router (0 when unlinked). Wire object ids are client-scoped;
    /// `WlCompositor` resolves collisions before this value reaches the model. This
    /// is the single home for surface→window identity: the router driver sets it
    /// when the role is created, and focus/scene/activation resolve a `Window` back
    /// to its surface through it.
    package var surfaceObjectId: UInt32 = 0 {
        didSet {
            if surfaceObjectId != oldValue { onSurfaceObjectIdChange?(self, oldValue) }
        }
    }
    /// Installed by `WindowList` when the window is added, so the list's
    /// `surfaceObjectId -> Window` index self-maintains when the id is (re)assigned
    /// after creation. `(window, oldValue)`. Nil for a detached window.
    package var onSurfaceObjectIdChange: ((Window, UInt32) -> Void)?
    /// Records a coarse `windowChanged` for the observation stream when a
    /// projected-relevant field changes. Installed by the model at creation; nil
    /// for a detached window. The model coalesces and dispatches per iteration.
    package var changeRecorder: ((DesktopChange) -> Void)?
    /// Human-readable title and application identity, normalized across sources:
    /// an xdg toplevel's `set_title`/`set_app_id`, or an Xwayland window's
    /// `_NET_WM_NAME` / `WM_CLASS` class. The single home for window metadata —
    /// the foreign-toplevel projection and native-command identity matching read
    /// these, not the per-source role objects.
    package var title: String = "" {
        didSet { if title != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var appId: String = "" {
        didSet { if appId != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var mapped: Bool = false {
        didSet {
            guard mapped != oldValue else { return }
            if mapped {
                presentationActor.mapState = .mapped
            } else if !presentationActor.hasClosingFade() {
                presentationActor.mapState = .unmapped
            }
            changeRecorder?(.windowChanged(id))
        }
    }
    package var protocolState: WindowProtocolState = .init()
    package var policyState: WindowPolicyState = .init()
    /// Geometry the compositor has requested but the client may not have committed.
    package private(set) var requestedFrame: WindowRect?
    /// Geometry backed by the latest acknowledged client content.
    package private(set) var committedFrame: WindowRect?
    package var requestedMaximized: Bool = false
    package var requestedFullscreen: Bool = false
    package var fullscreenTarget: FullscreenTarget = .automatic
    package var preferredOutputID: DisplayID?
    package var currentOutputID: DisplayID? {
        didSet { if currentOutputID != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var specialOutputID: DisplayID?
    package var activeMaximized: Bool = false {
        didSet { if activeMaximized != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var activeFullscreen: Bool = false {
        didSet { if activeFullscreen != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var managedAppWindow: Bool = true
    // Window visibility. `minimized` is driven by an explicit minimize request;
    // `spaceHidden` by workspace (space) activation. Both default to visible.
    package var minimized: Bool = false {
        didSet { if minimized != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var spaceHidden: Bool = false {
        didSet { if spaceHidden != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var wantsKeyboardFocus: Bool = true
    package var committedLogicalSize: RenderSize = RenderSize(w: 1, h: 1)
    /// The committed buffer's pixel extent (the full `wl_surface` buffer size,
    /// including any CSD margins) — the backing layer's source size before the
    /// presented/base scale. Set by the render driver on each commit.
    package var committedBufferSize: RenderSize = RenderSize(w: 0, h: 0)
    /// The client content's offset within the slot (negated xdg geometry origin),
    /// set by the render driver from the committed window geometry.
    package var contentOffsetInSlot: WindowContentOffset = .init()
    package var tileEdges: TileEdges = .init()
    /// Window decoration intent (the `NSWindow.StyleMask` analog). The frame
    /// view derives the titlebar, border, and standard buttons — and thus the
    /// chrome geometry — from this. `.borderless` (the default) draws no server
    /// chrome; managed xdg toplevels are seeded `.titledResizable`. Owned by the
    /// decoration-resolution policy.
    package var styleMask: WindowStyleMask = .borderless
    package var restoreRect: WindowRect?
    package var restoreOutputID: DisplayID?
    package var layerHost: LayerHost?
    /// Stacking band (0 normal, +1 above, -1 below). `WindowList.items` is kept
    /// level-sorted by `insertionIndex`, so a level change must re-position the
    /// window into its new band — the list wires `onLevelChange` to do that.
    package var level: Int32 = 0 {
        didSet { if level != oldValue { onLevelChange?(self) } }
    }
    /// Set by `WindowList.add` to restack this window when its `level` changes; nil
    /// before the window is added (add() does the initial band-correct placement).
    package var onLevelChange: ((Window) -> Void)?
    /// The window this one is a child of (xdg set_parent / X11 transient-for).
    /// Drives parent-child stacking: a child is kept above its parent and the
    /// family travels together on raise. `nil` for ordinary top-level windows.
    package var parentWindowID: WindowID?
    /// Compositor-owned presentation state: the model frame and the tile motion
    /// easing the window's layers to it. The scene feeder authors the model frame
    /// and the motion's springs; the configure path seeds it
    /// (`seedPresentationActorToRect`) and begins motions
    /// (`beginTileMotion`). Distinct from `policyState` (the
    /// authorized slot) and `committedLogicalSize` (the client's committed extent).
    package var presentationActor = WindowPresentationActor()

    package init(id: WindowID, source: WindowSource) {
        self.id = id
        self.source = source
    }

    package func logicalSize() -> RenderSize { committedLogicalSize }
    package func layoutSize() -> RenderSize {
        if policyState.layoutWidth == 0 || policyState.layoutHeight == 0 {
            return logicalSize()
        }
        return RenderSize(w: Double(policyState.layoutWidth), h: Double(policyState.layoutHeight))
    }
    /// The window's frame rect — the outer rectangle the user sees and
    /// manipulates, including server-drawn chrome. Authoritative for layout,
    /// stacking, placement, and hit-testing. The client content occupies
    /// `contentRect()`, inset by `chromeInsets`.
    package func currentRect() -> WindowRect {
        requestedFrame ?? policyState.currentRect(size: layoutSize())
    }

    package func currentCommittedRect() -> WindowRect {
        committedFrame ?? policyState.currentRect(size: logicalSize())
    }

    /// The window's frame view (the `NSThemeFrame` analog): owns the titlebar,
    /// border, and standard window buttons derived from the style mask, with
    /// fullscreen suppression applied. Drives the chrome geometry and rendering.
    package var frameView: WindowFrameView {
        WindowFrameView(styleMask: styleMask, fullscreen: activeFullscreen)
    }

    /// The chrome reservation between the frame rect and the content rect, after
    /// fullscreen suppression. Zero for borderless / fullscreen windows.
    package var chromeInsets: WindowEdgeInsets { frameView.contentInsets }

    /// The content rect for a given frame rect, removing the chrome insets.
    /// Mirrors `NSWindow.contentRect(forFrameRect:)`.
    package func contentRect(forFrameRect frame: WindowRect) -> WindowRect {
        let insets = chromeInsets
        return WindowRect(
            x: frame.x + insets.left,
            y: frame.y + insets.top,
            width: UInt32(max(1, Double(frame.width) - insets.horizontal)),
            height: UInt32(max(1, Double(frame.height) - insets.vertical))
        )
    }

    /// The frame rect for a given content rect, adding the chrome insets.
    /// Mirrors `NSWindow.frameRect(forContentRect:)`.
    package func frameRect(forContentRect content: WindowRect) -> WindowRect {
        let insets = chromeInsets
        return WindowRect(
            x: content.x - insets.left,
            y: content.y - insets.top,
            width: UInt32(max(1, Double(content.width) + insets.horizontal)),
            height: UInt32(max(1, Double(content.height) + insets.vertical))
        )
    }

    /// The client content rect for this window's current frame rect.
    package func contentRect() -> WindowRect { contentRect(forFrameRect: currentRect()) }

    // MARK: - Compositor-owned presentation (the tiling spring)

    /// The model frame rect (the authorized outer rect) as a continuous
    /// `PresentationRect`. The spring's fallback target before the actor is seeded.
    private func modelPresentationRect() -> PresentationRect {
        let rect = currentRect()
        return PresentationRect(x: rect.x, y: rect.y, w: Double(rect.width), h: Double(rect.height))
    }

    /// The window's model frame: where it is, whatever its layers are still
    /// easing toward. Before the actor is seeded, the model rect.
    package func targetRenderRect() -> PresentationRect {
        if presentationActor.initialized { return presentationActor.modelRect }
        return modelPresentationRect()
    }

    /// Snap the presentation actor to `rect` with no animation (first map / a hard
    /// placement). Mirrors `Window.seedPresentationActorToRect`.
    package func seedPresentationActorToRect(_ rect: PresentationRect, slotGeneration: UInt64) {
        presentationActor.snapTo(rect, slotGeneration: slotGeneration)
    }

    /// Move to `finalRect` with the tiling spring. The compositor owns the motion;
    /// the client is asked for the final size and its buffer is scaled onto the
    /// eased frame. A redundant re-present for the same target leaves the motion
    /// in flight untouched.
    package func beginTileMotion(finalRect: PresentationRect, slotGeneration: UInt64) {
        if presentationActor.tileMotionTargetsRect(finalRect) { return }
        presentationActor.beginTileMotion(finalRect: finalRect, slotGeneration: slotGeneration)
    }

    package func hasActiveTileMotion() -> Bool { presentationActor.hasActiveTileMotion() }

    /// The tile motion whose springs the scene has yet to author, by generation.
    package func unauthoredTileMotion() -> UInt64? {
        guard let motion = presentationActor.tileMotion, !motion.authored else { return nil }
        return motion.generation
    }

    package func markTileMotionAuthored() {
        presentationActor.tileMotion?.authored = true
    }

    /// The springs of motion `generation` presented their last frame.
    package func noteTileMotionRested(generation: UInt64) {
        presentationActor.noteTileMotionRested(generation: generation)
    }

    /// What the window's layers may cover, wherever a motion has them.
    package func sceneExtent() -> PresentationRect {
        presentationActor.initialized ? presentationActor.sceneExtent() : modelPresentationRect()
    }

    package func hasActiveClosingFade() -> Bool {
        presentationActor.hasClosingFade()
    }

    package func unauthoredClosingFade() -> UInt64? { presentationActor.unauthoredClosingFade() }

    package func markClosingFadeAuthored() { presentationActor.markClosingFadeAuthored() }

    package func noteClosingFadeFinished(generation: UInt64) {
        presentationActor.noteClosingFadeFinished(generation: generation)
    }

    package func closingFadeFinished() -> Bool { presentationActor.closingFadeFinished() }

    package func activeTransitionGeneration() -> UInt64? {
        presentationActor.transitionGeneration()
    }

    @discardableResult
    package func installTileCrossfade(
        snapshotHandle: UInt64
    ) -> (generation: UInt64, replaced: WindowTransitionRetirement?) {
        presentationActor.installTileCrossfade(snapshotHandle: snapshotHandle)
    }

    @discardableResult
    package func installClosingFade(
        snapshotHandle: UInt64,
        destroyWindowOnCompletion: Bool
    ) -> (generation: UInt64, replaced: WindowTransitionRetirement?) {
        presentationActor.installClosingFade(
            snapshotHandle: snapshotHandle,
            frozenRect: targetRenderRect(),
            destroyWindowOnCompletion: destroyWindowOnCompletion)
    }

    package func requireWindowDestructionAfterClosing() {
        presentationActor.requireWindowDestructionAfterClosing()
    }

    /// The window's model opacity: zero once a close fades it.
    package func windowPresentationOpacity() -> Double {
        presentationActor.closingOpacity()
    }

    /// The model opacity of the transient snapshot overlay. A close fades the
    /// entire root, so its frozen overlay stays opaque within that root; a tile
    /// dissolves the snapshot over live client content as the frame eases.
    package func transitionOverlayOpacity() -> Double {
        switch presentationActor.transition {
        case .tile: 0
        case .closing, nil: 1
        }
    }

    @discardableResult
    package func takePresentationTransition(
        generation: UInt64? = nil
    ) -> WindowTransitionRetirement? {
        presentationActor.takeTransition(generation: generation)
    }

    /// Settle the tile motion once its springs have rested and the client's
    /// buffer has landed, or after the grace backstop, for the frame aimed at
    /// `nanoseconds`. Returns whether the motion is still in flight.
    @discardableResult
    package func settleTileMotion(atNanoseconds nanoseconds: UInt64) -> Bool {
        guard var motion = presentationActor.tileMotion, motion.rested else {
            return presentationActor.tileMotion != nil
        }
        let restedAt = motion.restedAtNs ?? nanoseconds
        if motion.restedAtNs == nil {
            motion.restedAtNs = nanoseconds
            presentationActor.tileMotion = motion
        }
        // The client was asked for the final size at tile start; settle once its
        // crisp native buffer has committed (committed ≈ final, transform on
        // identity) or after a grace period for an unresponsive client.
        let committed = logicalSize()
        let reachedFinal =
            abs(committed.w - motion.finalRect.w) < PresentationTiming.tileSettleEps
            && abs(committed.h - motion.finalRect.h) < PresentationTiming.tileSettleEps
        let graceExpired =
            Double(nanoseconds &- restedAt) / 1_000_000_000
            > PresentationTiming.tileSettleGraceSeconds
        // Whether the client has committed a buffer in response to the tile
        // configure. Until it has, `committed` is the stale PRE-tile extent.
        let clientResponded =
            presentationActor.currentSlotGeneration != motion.startSlotGeneration
        if reachedFinal || (clientResponded && graceExpired) {
            // Land on the client's ACTUAL committed size at the final tile origin
            // (not the requested tile size) so the published presented/base scale
            // lands on identity — a client that quantizes or ignores the resize
            // would otherwise render soft forever.
            presentationActor.settleTileMotion(
                PresentationRect(
                    x: motion.finalRect.x, y: motion.finalRect.y, w: committed.w, h: committed.h))
            return false
        }
        if graceExpired {
            // The client never committed a tile-response buffer within the grace
            // window; stay on the requested tile size and let the post-settle
            // frame track the client's buffer (crisp) when it commits.
            presentationActor.settleTileMotion(motion.finalRect)
            return false
        }
        return true
    }

    /// Eligible to appear in the rendered scene: mapped (or animating closed) and
    /// not hidden by minimize or an inactive space.
    package func visibleInScene() -> Bool {
        (mapped || presentationActor.hasClosingFade()) && !minimized && !spaceHidden
    }
    /// Eligible to receive pointer/keyboard input: mapped, not minimized, not
    /// space-hidden.
    package func eligibleForInput() -> Bool {
        mapped && !minimized && !spaceHidden
    }
    package func isManagedAppWindow() -> Bool { managedAppWindow }

    /// Cross-level fullscreen-occlusion decision against `owner`: `false` if this
    /// window sits above the owner's level, `true` if below, `nil` if same level
    /// (the caller breaks the tie by back-to-front z-order).
    package func occludedByFullscreen(at owner: Window) -> Bool? {
        if owner === self { return false }
        if level > owner.level { return false }
        if level < owner.level { return true }
        return nil
    }

    package func consumeAckedConfigure(serial: UInt32) -> WindowPendingConfigure? {
        guard let configure = protocolState.consumeAcked(serial) else { return nil }
        applyAcceptedConfigure(configure)
        return configure
    }

    package func setGeometry(_ rect: WindowRect) {
        setRequestedFrame(rect)
        acceptCommittedFrame(rect)
    }

    package func setRequestedFrame(_ rect: WindowRect) {
        requestedFrame = rect
        policyState.setLayoutRect(rect)
    }

    package func acceptCommittedFrame(_ rect: WindowRect) {
        committedFrame = rect
        policyState.setLayoutPosition(rect.x, rect.y)
    }

    /// Move compositor-owned placement during a direct manipulation without
    /// pretending that the client committed a new buffer extent.
    package func moveRequestedAndCommittedFrame(to rect: WindowRect) {
        setRequestedFrame(rect)
        let committed = currentCommittedRect()
        acceptCommittedFrame(
            WindowRect(
                x: rect.x, y: rect.y,
                width: committed.width, height: committed.height))
    }

    package func applyAcceptedConfigure(_ configure: WindowPendingConfigure) {
        // Accept the placement, but not the size: the window's real size comes
        // from its committed geometry (`setGeometry`, driven by the client's
        // buffer). A fixed-size window acks a configure it won't honor and never
        // re-commits, so trusting the configured size left the manager believing
        // it was e.g. 800x600 and re-imposing that on every focus/tile configure.
        policyState.setLayoutPosition(configure.rect.x, configure.rect.y)
        activeMaximized = configure.activeMaximized
        activeFullscreen = configure.activeFullscreen
        specialOutputID = configure.specialOutputID
    }
}
