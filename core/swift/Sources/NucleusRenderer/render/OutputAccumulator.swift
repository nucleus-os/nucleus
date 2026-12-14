internal import NucleusGraphics
// compositor-owned framebuffer that persists across output frames: scene
// composition draws into it, the backdrop path samples its prefix snapshot at
// the z-order checkpoint, screenshots/captures copy from it, and the present
// pass samples it into the current scanout image.
//
// The invalidation/resize bookkeeping (`AccumulatorState`) is a pure value
// type, tested hardware-independently. The GPU-backed `OutputAccumulator`
// (persistent Graphite surface + prefix snapshot + present copy) runs
// best-effort where a Graphite context exists.

internal import NucleusFramePlanning
import NucleusSkiaGraphiteBridge

/// Pure resize + invalidation bookkeeping, mirroring `PersistentOutput`'s
/// `redrawn_gen` discipline: a freshly allocated accumulator (or one whose
/// dimensions changed, or one explicitly invalidated) needs a full redraw before
/// its prior contents can be trusted. The store bumps `invalidationGen`; the
/// accumulator records the generation it last fully redrew at.
struct AccumulatorState: Equatable {
    private(set) var width: Int32
    private(set) var height: Int32
    /// The colors the backing holds: 8-bit sRGB, or half-float extended sRGB.
    private(set) var range: ContentRange
    /// Bumped on resize or explicit invalidation. Starts at 1 so a fresh
    /// accumulator (redrawnGen 0) is below it and needs a full redraw.
    private(set) var invalidationGen: UInt64
    /// The generation this accumulator was last fully redrawn at.
    private(set) var redrawnGen: UInt64

    init(width: Int32, height: Int32, range: ContentRange = .standard) {
        self.width = width
        self.height = height
        self.range = range
        self.invalidationGen = 1
        self.redrawnGen = 0
    }

    /// Prior contents cannot be trusted until a full redraw catches up.
    var needsFullRedraw: Bool { redrawnGen < invalidationGen }

    /// Record that the whole accumulator was redrawn this frame.
    mutating func markRedrawn() { redrawnGen = invalidationGen }

    /// Discard prior contents (e.g. scale change, output reconfiguration).
    mutating func invalidate() { invalidationGen += 1 }

    /// Reconcile to a new size. Returns true when the dimensions changed and the
    /// backing must be reallocated (which also invalidates prior contents).
    mutating func resize(width: Int32, height: Int32) -> Bool {
        if width == self.width && height == self.height { return false }
        self.width = width
        self.height = height
        invalidationGen += 1
        return true
    }

    /// Reconcile to `range`. Returns true when the range changed and the
    /// backing must be reallocated in the other format, which also
    /// invalidates prior contents.
    mutating func reformat(_ range: ContentRange) -> Bool {
        if range == self.range { return false }
        self.range = range
        invalidationGen += 1
        return true
    }
}

/// The GPU-backed accumulator: a persistent Graphite `Surface` plus the prefix
/// snapshot the backdrop path samples. Reference type (one per output, held for
/// the output's lifetime). The accumulator surface and prefix image are tied to
/// the recorder passed in; the compositor drives one persistent recorder, so the
/// surface validly persists across frames and recordings.
/// Render-thread-confined owner of the Graphite surface and prefix snapshot;
/// both values are released before their recorder/context is torn down.
@safe final class OutputAccumulator {
    let outputId: UInt64
    private(set) var state: AccumulatorState
    private(set) var surface: nucleus.skia.Surface
    /// The accumulator content snapshotted before the first backdrop effect runs
    /// this frame; the `.behind_window` capture samples this instead of the live
    /// accumulator, decoupling capture correctness from per-frame damage.
    private(set) var prefix: nucleus.skia.Image?

    private init(outputId: UInt64, state: AccumulatorState, surface: nucleus.skia.Surface) {
        self.outputId = outputId
        self.state = state
        unsafe self.surface = surface
    }

    /// Allocate the persistent accumulator surface for `outputId`. Returns nil if
    /// the recorder cannot make the render target (no GPU / unsupported size).
    static func create(
        recorder: nucleus.skia.Recorder, outputId: UInt64, width: Int32, height: Int32,
        range: ContentRange
    ) -> OutputAccumulator? {
        let surface = unsafe recorder.makeOffscreenSurface(width, height, range.surfaceRange)
        guard unsafe surface.isValid() else { return nil }
        return unsafe OutputAccumulator(
            outputId: outputId,
            state: AccumulatorState(width: width, height: height, range: range),
            surface: surface)
    }

    /// Reconcile the accumulator to `width`×`height` and `range`, reallocating
    /// the surface when either changes. Returns false if a needed reallocation
    /// failed.
    func ensure(
        recorder: nucleus.skia.Recorder, width: Int32, height: Int32, range: ContentRange
    ) -> Bool {
        var proposed = state
        let resized = proposed.resize(width: width, height: height)
        let reformatted = proposed.reformat(range)
        guard resized || reformatted else { return true }
        let reallocated = unsafe recorder.makeOffscreenSurface(
            width, height, range.surfaceRange)
        guard unsafe reallocated.isValid() else { return false }
        unsafe surface = reallocated
        state = proposed
        unsafe prefix = nil
        return true
    }

    /// The accumulator's canvas — scene composition draws here.
    var canvas: nucleus.skia.Canvas { unsafe surface.getCanvas() }

    /// Repair the damaged area in draw order. Each backdrop sees the
    /// accumulator snapshot from immediately before its own draw.
    func composite(
        plan: FramePlan, damage: FrameDamage, background: nucleus.skia.Color,
        textures: [PlanTextureReference: nucleus.skia.Image],
        shadows: [UInt64: nucleus.skia.Image]
    ) -> (drawn: Int, backdropDraws: Int) {
        guard damage.full || damage.bounds != nil else { return (0, 0) }
        let canvas = unsafe self.canvas
        if let bounds = damage.bounds, !damage.full {
            unsafe canvas.save()
            unsafe canvas.clipRect(FramePlanRenderer.rectF(planRectFromDamageRect(bounds)), false)
        }
        unsafe canvas.clear(background)
        let result = unsafe FramePlanRenderer.composite(
            ops: plan.ops, onto: canvas, snapshot: { unsafe self.snapshotImage() },
            resolveTexture: { unsafe textures[$0] }, resolveShadow: { unsafe shadows[$0] })
        if damage.full {
            markRedrawn()
        } else {
            unsafe canvas.restore()
        }
        return result
    }

    /// Snapshot the live accumulator into the prefix buffer (taken once per frame
    /// before the first backdrop effect). Mirrors `snapshotPrefix`.
    func snapshotPrefix() {
        unsafe prefix = surface.snapshotImage()
    }

    /// The current accumulator content as an image (the present + capture source).
    func snapshotImage() -> nucleus.skia.Image {
        unsafe surface.snapshotImage()
    }

    /// Present: sample the composited accumulator into `target`, stretching it to
    /// fill. Returns false if either side is unusable.
    func present(onto target: nucleus.skia.Surface, alpha: Float = 1) -> Bool {
        unsafe present(onto: target, source: nil, alpha: alpha)
    }

    func present(
        onto target: nucleus.skia.Surface, source: nucleus.skia.RectF?, alpha: Float = 1
    ) -> Bool {
        unsafe FramePlanRenderer.present(
            surface.snapshotImage(), source: source, onto: target, alpha: alpha)
    }

    /// Convenience pass-throughs to the resize/invalidation state.
    var needsFullRedraw: Bool { state.needsFullRedraw }

    /// Whether the accumulator already holds a `width`×`height` frame of
    /// `range` colors, needing no reallocation and no full redraw.
    func holds(width: Int32, height: Int32, range: ContentRange) -> Bool {
        state.width == width && state.height == height && state.range == range
            && !state.needsFullRedraw
    }
    func markRedrawn() { state.markRedrawn() }
    func invalidate() {
        state.invalidate()
        unsafe prefix = nil
    }
}
