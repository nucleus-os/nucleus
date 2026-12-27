internal import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
import SkiaGraphiteBridge

/// A Graphite surface that compositions are drawn into, confined to its
/// recorder. Backdrops read it through filter scratch or an independent prefix
/// copy, and presentation reads it finished, in queue order. Skia keeps the
/// backing for submitted uses after its last owner lets go.
@safe struct CompositionSurface {
    private let surface: nucleus.skia.Surface

    /// Nil when the recorder cannot make the render target: there is no GPU,
    /// or it supports no such size.
    init?(recorder: nucleus.skia.Recorder, format: CompositionFormat) {
        let surface = unsafe recorder.makeOffscreenSurface(
            format.width, format.height, format.range.surfaceRange)
        guard unsafe surface.isValid() else { return nil }
        unsafe self.surface = surface
    }

    var canvas: nucleus.skia.Canvas { unsafe surface.getCanvas() }

    func bind(_ role: nucleus.skia.FrameAttachment, to recording: nucleus.skia.Recording) -> UInt64
    {
        unsafe recording.bindAttachment(role, surface)
    }

    /// Draw one pass of `composition`, whose passes bring the surface up to
    /// `plan`.
    func draw(
        _ pass: FrameComposition.Pass, of composition: FrameComposition, in plan: FramePlan,
        background: nucleus.skia.Color, resources: FrameResources
    ) -> (drawn: Int, backdropDraws: Int) {
        unsafe FramePlanRenderer.draw(
            pass, of: composition, in: plan, onto: surface, background: background,
            resources: resources)
    }

    /// Sample only after composition, into a different target. The current
    /// recording submits before any later frame can write this surface.
    func presentationImage() -> nucleus.skia.Image {
        unsafe surface.imageView()
    }

    /// Draw `source` of the finished composition, or all of it, over all of
    /// `target`. Returns false if either side is unusable.
    func present(
        onto target: nucleus.skia.Surface, source: nucleus.skia.RectF? = nil
    ) -> Bool {
        unsafe FramePlanRenderer.present(presentationImage(), source: source, onto: target)
    }
}
