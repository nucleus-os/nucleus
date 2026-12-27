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
/// use by no submission when it is drawn into. Only a page can be: a submission
/// before may sample it, which drawing there has to wait for. The painter keeps
/// the images it draws into or reads until the device is done with them.
package protocol FramePainter: AnyObject {
    /// Find `pictures`, which the paintings to be drawn next draw.
    func gather(_ pictures: [UInt64])

    /// What `pictures`, which a painting draws, are now, where they are shown
    /// at `headroom`.
    func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies

    /// The colors that `content` and its pictures hold.
    func range(of content: PaintContentStore.Content) -> ContentRange

    /// Record what covers `image` with what `drawing` asks for of `production`.
    /// Where `drawing` has a place, `image` is its page, and all of the page
    /// outside the place stays as it is.
    func draw(
        _ production: PaintProduction, as drawing: PaintedImages<CompositionImage>.Drawing,
        into image: CompositionImage
    ) throws(CompositionError)

    /// Record what covers `image` with `shadow`.
    func draw(_ shadow: ShadowKey, into image: CompositionImage) throws(CompositionError)

    /// Whether anything is recorded that fills an image frames sample. That
    /// can have been between frames, for a picture that was decoded.
    var hasRecorded: Bool { get }

    /// Submit all that was recorded as `serial`, which is higher than any
    /// before it. When `isTimed`, the device notes how long it takes, for
    /// whoever asks the painter. When this throws, nothing that was recorded can
    /// be counted on.
    func submit(as serial: UInt64, isTimed: Bool) throws(CompositionError)

    /// The images that work the queue has filled or read, that no frame has
    /// taken over since, and that something still holds: being among them keeps
    /// none. The `use` of each is the last one of that work.
    func filled() -> [CompositionImage]

    /// The queue has a frame that leaves all of `filled()` to be sampled.
    func wereTakenOver()

    /// Drop all that was recorded.
    func discard()

    /// Look at what completed, and let go of what that kept.
    func retire()

    /// The system is short of memory: let go of what is only kept for reuse.
    func relieveMemory()
}
#endif
