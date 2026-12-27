package import FrameExecution
internal import FramePlanning
package import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

internal import struct NucleusGeometry.Rect
internal import struct NucleusPresentation.OutputPixelSize

extension RenderCore {
    /// Observe whether an image handle has crossed the renderer's typed
    /// decode/upload boundary. This is an acceptance signal, not a draw API.
    package func imageResidency(
        for handle: UInt64
    ) -> RenderImageResidency {
        frameDriver?.imageResidency(handle: handle) ?? .unknown
    }

    /// The terminal reason for the handle's current source generation.
    package func imageFailure(
        for handle: UInt64
    ) -> ImageDecodeFailure? {
        frameDriver?.imageFailure(handle: handle)
    }

    package func attachOutputGeometry(
        outputID: UInt64,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        pixelWidth: UInt32, pixelHeight: UInt32, fractionalScale: Double
    ) {
        if frameDriver == nil {
            _ = recreateGraphiteRenderer()
        }
        let metadata = OutputTargetMetadata(
            outputId: outputID,
            logicalRect: LogicalRect(
                x: logicalX, y: logicalY, width: logicalWidth, height: logicalHeight),
            pixelSize: PixelSize(width: pixelWidth, height: pixelHeight),
            fractionalScale: fractionalScale)
        withdrawFrame(outputID: outputID)
        admission.attach(outputID: outputID, target: RenderTargetAssembly.make(metadata))
    }

    /// Move or rescale an attached output without reattaching it. Its pixel
    /// size stays; the next frame composes the new placement in full.
    package func updateOutputGeometry(
        outputID: UInt64,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double
    ) {
        guard let target = admission.target(outputID: outputID) else { return }
        admission.updateTarget(
            outputID: outputID,
            RenderTargetAssembly.make(
                OutputTargetMetadata(
                    outputId: outputID,
                    logicalRect: LogicalRect(
                        x: logicalX, y: logicalY, width: logicalWidth, height: logicalHeight),
                    pixelSize: target.pixelSize,
                    fractionalScale: fractionalScale)))
    }

    /// Convert `outputID`'s frames for a display showing `color`, into
    /// buffers of `targetBits` per component, through its final pass. The
    /// next frame is drawn whole.
    package func setOutputColor(outputID: UInt64, color: OutputColorState, targetBits: Int) {
        admission.setColor(outputID: outputID, (color, targetBits))
    }

    /// Render images with a gain map on `outputID` for a display with
    /// `headroom`: its brightest color over standard white. An output without
    /// one renders at its color state's headroom, one when it has none. The
    /// next frame is drawn whole.
    package func setOutputHeadroom(outputID: UInt64, headroom: Float) {
        admission.setHeadroom(outputID: outputID, headroom)
    }

    /// Present `outputID` as its composition is, without a final pass. The
    /// next frame is drawn whole.
    package func clearOutputColor(outputID: UInt64) {
        admission.setColor(outputID: outputID, nil)
    }

    /// Adjust the colors `outputID`'s final pass converts with. The next frame
    /// is drawn whole where that changes them.
    package func setColorAdjustment(outputID: UInt64, _ adjustment: OutputColorAdjustment) {
        admission.setAdjustment(outputID: outputID, adjustment)
    }

    /// What `outputID`'s final pass converts with; nil when it has none.
    package func colorPipeline(outputID: UInt64) -> OutputColorPipeline? {
        admission.colorPipeline(outputID: outputID)
    }

    /// `outputID`'s `OutputColorPipeline.scanoutSpace`; sRGB for an output
    /// without a final pass.
    package func outputScanoutSpace(_ outputID: UInt64) -> SurfaceColorSpace? {
        admission.scanoutSpace(outputID: outputID)
    }

    /// The colors `clientSurfaceID`'s buffers hold: what its client declared,
    /// sRGB when it declared none or a space the renderer cannot convert
    /// from.
    package func clientSurfaceColor(_ clientSurfaceID: UInt64) -> SurfaceColor {
        clientColors[clientSurfaceID]?.color ?? .sRGB
    }

    /// Forget an output its backend detached, and let go of all that is kept
    /// for it.
    package func detachOutputGeometry(outputID: UInt64) {
        withdrawFrame(outputID: outputID)
        admission.detach(outputID: outputID)
        composer?.forget(output: outputID)
        frameDriver?.forget(output: outputID)
        outputsLackingRoom.remove(outputID)
        scannedOutBuffers[outputID] = nil
        failFrameCopies(outputID: outputID)
    }
}
