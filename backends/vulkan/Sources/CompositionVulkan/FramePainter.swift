#if os(Linux) || os(Android) || os(Windows)
package import FrameExecution
package import FramePlanning
package import NucleusGraphics
package import RenderModel

/// Draws what the composer has no program for, such as text, paths and blurs,
/// into images that frames then sample.
///
/// It works on the queue that takes the composer's frames, and gives it all
/// that one frame needs in one submission, right before the frame's own. The
/// order of the two is all that a frame waits by.
///
/// Every image it is given has `CompositionImage.paintedUsage`, and is still in
/// use by no submission when it is drawn into. The painter keeps those it draws
/// into or reads until the device is done with them.
package protocol FramePainter: AnyObject {
    /// What `pictures`, which a painting draws, are now, where they are shown
    /// at `headroom`.
    func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies

    /// The colors that `content` and its pictures hold.
    func range(of content: PaintContentStore.Content) -> ContentRange

    /// Record what covers `image` with what `drawing` asks for of `production`.
    func draw(
        _ production: PaintProduction, as drawing: PaintedImages<CompositionImage>.Drawing,
        into image: CompositionImage
    ) throws(CompositionError)

    /// Record what covers `image` with `shadow`.
    func draw(_ shadow: ShadowKey, into image: CompositionImage) throws(CompositionError)

    /// Submit all that was recorded as `serial`, which is higher than any
    /// before it, and leave each image drawn into as frames sample it. When
    /// this throws, nothing that was recorded can be counted on.
    func submit(as serial: UInt64) throws(CompositionError)

    /// Drop all that was recorded.
    func discard()

    /// Look at what completed, and let go of what that kept.
    func retire()

    /// The system is short of memory: let go of what is only kept for reuse.
    func relieveMemory()
}
#endif
