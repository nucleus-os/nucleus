package import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Tracy

internal import struct NucleusTypes.OutputPixelSize
internal import struct NucleusTypes.Rect

@MainActor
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

    /// Publish the session-lock composition. A change forces a redraw; while locked,
    /// `renderReady` also redraws every ready output each pass so the blank appears
    /// immediately and stays up regardless of tree damage.
    package func setLockComposition(_ value: [UInt64: Set<ContextID>]?) {
        if value != lockComposition {
            lockComposition = value
            lockCompositionGeneration &+= 1
            if lockCompositionGeneration == 0 { lockCompositionGeneration = 1 }
        }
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
        outputTargets[outputID] = RenderTargetAssembly.make(metadata)
        outputsNeedingInitialFrame.insert(outputID)
        outputPresentationLedger.attach(outputID)
    }

    /// Move or rescale an attached output without reattaching it. Its pixel
    /// size stays; the next frame composes the new placement in full.
    package func updateOutputGeometry(
        outputID: UInt64,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double
    ) {
        guard let target = outputTargets[outputID] else { return }
        outputTargets[outputID] = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: outputID,
                logicalRect: LogicalRect(
                    x: logicalX, y: logicalY, width: logicalWidth, height: logicalHeight),
                pixelSize: target.pixelSize,
                fractionalScale: fractionalScale))
        outputsNeedingInitialFrame.insert(outputID)
    }

    /// Associate a presentation surface with the retained scene contexts it
    /// presents. Context order is visual back-to-front order.
    ///
    /// Passing an empty list intentionally presents no retained roots. Callers
    /// that do not install an association retain compositor-output behavior.
    package func setOutputRootContexts(
        outputID: UInt64,
        contextIDs: [UInt32]
    ) {
        var seen = Set<ContextID>()
        let contexts = contextIDs.compactMap { rawValue in
            let id = ContextID(raw: rawValue)
            return rawValue != 0 && seen.insert(id).inserted ? id : nil
        }
        guard
            outputRootContexts[outputID] != contexts
                || outputRootLayerIDs[outputID] != nil
        else { return }
        outputRootContexts[outputID] = contexts
        outputRootLayerIDs[outputID] = nil
        outputsNeedingInitialFrame.insert(outputID)
    }

    /// Associate a standalone presentation surface with exact entry roots in
    /// one retained context. Root IDs are layer identities returned by scene
    /// publication. An empty list deliberately clears the target until its
    /// owning window has published a root.
    package func setOutputRoots(
        outputID: UInt64,
        contextID: UInt32,
        rootLayerIDs: [UInt64]
    ) {
        let contexts = contextID == 0 ? [] : [ContextID(raw: contextID)]
        var seenRoots = Set<UInt64>()
        let roots = rootLayerIDs.filter {
            $0 != 0 && seenRoots.insert($0).inserted
        }
        guard
            outputRootContexts[outputID] != contexts
                || outputRootLayerIDs[outputID] != roots
        else { return }
        outputRootContexts[outputID] = contexts
        outputRootLayerIDs[outputID] = roots
        outputsNeedingInitialFrame.insert(outputID)
    }

    /// Drop an output's geometry (the backend detached it) and its persistent GPU
    /// accumulator, so a removed output leaks neither.
    package func detachOutputGeometry(outputID: UInt64) {
        outputTargets[outputID] = nil
        outputRootContexts[outputID] = nil
        outputRootLayerIDs[outputID] = nil
        outputsNeedingInitialFrame.remove(outputID)
        outputPresentationLedger.detach(outputID)
        frameDriver?.dropAccumulator(output: outputID)
        scannedOutSurfaces[outputID] = nil
        shownFrameCounts[outputID] = nil
        failFrameCopies(outputID: outputID)
    }

    // MARK: - The render loop

    /// Record one frame for `outputID` into the backend-acquired `target` image:
    /// wrap a transient Graphite surface over it, composite the retained tree, and
    /// submit. Returns true when a frame was presented (the backend then scans it
    /// out). Does not flip/present — that is the backend's `present`.
}
