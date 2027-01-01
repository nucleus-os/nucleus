internal import FrameExecution
internal import BitmeadowGraphics
internal import RenderModel

/// What a `RenderCore` knows of the content that one submission samples.
///
/// It borrows the core so the core remains the lifetime root. Every lookup runs
/// before the submission's first pass is drawn.
final class RenderCoreComposerSource<GPU: RenderDevice & GraphiteDrawing>: ComposerSource {
    private unowned let owner: RenderCore<GPU>
    private let lease: SnapshotLease?

    init(owner: RenderCore<GPU>, lease: SnapshotLease?) {
        self.lease = lease
        self.owner = owner
    }

    func picture(_ handle: UInt64, outputID: UInt64) -> SampledImage? {
        guard let driver = owner.frameDriver, let source = lease?.images[handle]
        else { return nil }
        return driver.decodedImage(handle: handle, source: source, outputID: outputID)
    }

    func decoding(ofClientSurface id: UInt64, isOpaque: Bool) -> ColorDecoding? {
        owner.clientColors[id]?.decoding(isOpaque: isOpaque)
    }

    func snapshot(_ handle: UInt64) -> AnyObject? {
        guard let driver = owner.frameDriver,
            let shown = owner.snapshots.resolve(
                SnapshotHandle(raw: handle), in: driver.retiredSnapshots)
        else { return nil }
        return driver.snapshots.image(shown.texture.raw)
    }
}
