internal import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge

/// The single resource-resolution owner installed by `RenderCore`.
///
/// It borrows the core so the core remains the lifetime root. Every lookup runs
/// before a frame's first pass is drawn.
final class RenderCoreFrameResourceResolver<
    GPU: RenderDevice & GraphiteDrawing
>: FrameResourceResolver, ComposerSource {
    unowned let owner: RenderCore<GPU>

    private let lease: SnapshotLease?

    init(owner: RenderCore<GPU>, lease: SnapshotLease?) {
        self.lease = lease
        self.owner = owner
    }

    func hasPendingAcquire(forClientSurfaceID surfaceID: UInt64) -> Bool {
        (owner.gpu as? any GraphiteImageExchange)?.hasPendingAcquire(forClientSurface: surfaceID)
            ?? false
    }

    func paintImage(
        for handle: UInt64,
        outputID: UInt64
    ) -> nucleus.skia.Image? {
        unsafe picture(handle, outputID: outputID)?.image
    }

    func picture(_ handle: UInt64, outputID: UInt64) -> SampledImage? {
        guard let driver = owner.frameDriver,
            let source = lease?.images[handle]
        else {
            return nil
        }
        return driver.decodedImage(
            handle: handle,
            source: source,
            outputID: outputID)
    }

    func decoding(ofClientSurface id: UInt64, isOpaque: Bool) -> ColorDecoding? {
        owner.clientColors[id]?.decoding(isOpaque: isOpaque)
    }

    func snapshot(_ handle: UInt64) -> AnyObject? {
        guard let driver = owner.frameDriver, let name = name(ofSnapshot: handle, in: driver)
        else { return nil }
        return driver.snapshots.composed(name)
    }

    /// What `driver` knows the copy that the snapshot behind `handle` shows as.
    private func name(ofSnapshot handle: UInt64, in driver: FrameDriver) -> UInt64? {
        owner.snapshots.resolve(SnapshotHandle(raw: handle), in: driver.retiredSnapshots)?
            .texture.raw
    }

    func texture(
        for reference: PlanTextureReference
    ) -> nucleus.skia.Image? {
        guard let driver = owner.frameDriver else { return nil }
        switch reference.role {
        case .snapshot:
            guard let name = name(ofSnapshot: reference.handle.raw, in: driver)
            else { return nil }
            return unsafe driver.snapshots.image(name)
        case .content:
            return unsafe driver.clients.image(of: reference.handle.raw)
        case .paint, .remoteHost, .fill, .shell, .unknown:
            // Nothing outside the frame holds an image for these.
            return nil
        }
    }
}
