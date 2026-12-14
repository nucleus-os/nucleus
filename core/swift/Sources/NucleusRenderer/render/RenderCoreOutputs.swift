package import NucleusGraphics
internal import NucleusFramePlanning
package import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Tracy

internal import struct NucleusGeometry.Rect
internal import struct NucleusPresentation.OutputPixelSize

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

    /// Convert `outputID`'s frames for a display showing `color`, into
    /// buffers of `targetBits` per component, through its final pass. The
    /// next frame is drawn whole.
    package func setOutputColor(outputID: UInt64, color: OutputColorState, targetBits: Int) {
        if let current = outputColors[outputID], current.color == color,
            current.targetBits == targetBits
        {
            return
        }
        outputColors[outputID] = (color, targetBits)
        outputScanoutSpaces[outputID] = nil
        outputsNeedingInitialFrame.insert(outputID)
    }

    /// Render images with a gain map on `outputID` for a display with
    /// `headroom`: its brightest color over standard white. An output without
    /// one renders at its color state's headroom, one when it has none. The
    /// next frame is drawn whole.
    package func setOutputHeadroom(outputID: UInt64, headroom: Float) {
        let headroom = headroom.isFinite ? max(1, headroom) : 1
        guard outputHeadrooms[outputID] != headroom else { return }
        outputHeadrooms[outputID] = headroom
        outputsNeedingInitialFrame.insert(outputID)
    }

    /// The headroom images with a gain map render to on `outputID`.
    func outputHeadroom(_ outputID: UInt64) -> Float {
        outputHeadrooms[outputID] ?? Float(outputColors[outputID]?.color.headroom ?? 1)
    }

    /// Present `outputID` as its composition is, without a final pass. The
    /// next frame is drawn whole.
    package func clearOutputColor(outputID: UInt64) {
        guard outputColors.removeValue(forKey: outputID) != nil else { return }
        outputScanoutSpaces[outputID] = nil
        outputsNeedingInitialFrame.insert(outputID)
    }

    /// Apply a gamma-control ramp as the last color stage of `outputID`'s
    /// final pass; nil removes it.
    package func setOutputGammaRamp(outputID: UInt64, _ ramp: OutputGammaRamp?) {
        guard outputGammaRamps[outputID] != ramp else { return }
        outputGammaRamps[outputID] = ramp
        outputScanoutSpaces[outputID] = nil
        outputsNeedingInitialFrame.insert(outputID)
    }

    /// Apply a gamma-control ramp of `OutputGammaRamp.size` entries a
    /// channel; false, changing nothing, for any other size.
    package func applyGammaRamp(
        outputID: UInt64, red: [UInt16], green: [UInt16], blue: [UInt16]
    ) -> Bool {
        let size = OutputGammaRamp.size
        guard red.count == size, green.count == size, blue.count == size else { return false }
        setOutputGammaRamp(outputID: outputID, OutputGammaRamp(red: red, green: green, blue: blue))
        return true
    }

    /// Shift every output's white to `kelvin`; nil turns night light off.
    /// Returns whether the shift changed.
    @discardableResult
    package func setNightLight(kelvin: Double?) -> Bool {
        guard nightLightKelvin != kelvin else { return false }
        nightLightKelvin = kelvin
        outputScanoutSpaces.removeAll()
        outputsNeedingInitialFrame.formUnion(outputColors.keys)
        return true
    }

    /// What `outputID`'s final pass converts with; nil when it has none.
    package func colorPipeline(outputID: UInt64) -> OutputColorPipeline? {
        guard let output = outputColors[outputID] else { return nil }
        return OutputColorPipeline(
            color: output.color, nightLightKelvin: nightLightKelvin,
            gammaRamp: outputGammaRamps[outputID], targetBits: output.targetBits)
    }

    /// The color space whose client buffers `outputID` shows as they are,
    /// but for dithering: what a buffer must be in to go to its screen
    /// without composition. An output without a final pass shows sRGB; one
    /// whose night light or gamma ramp adjusts its colors shows none.
    package func outputScanoutSpace(_ outputID: UInt64) -> SurfaceColorSpace? {
        if let known = outputScanoutSpaces[outputID] { return known }
        let space: SurfaceColorSpace?
        if let pipeline = colorPipeline(outputID: outputID) {
            if pipeline.preservesSRGB {
                space = .sRGB
            } else if pipeline.nightLightKelvin == nil, pipeline.gammaRamp == nil {
                space = pipeline.color.encoding
            } else {
                space = nil
            }
        } else {
            space = .sRGB
        }
        outputScanoutSpaces[outputID] = .some(space)
        return space
    }

    /// The color space `clientSurfaceID`'s buffers are in: what its client
    /// declared, sRGB when it declared none or one the renderer cannot
    /// convert from.
    package func clientSurfaceColorSpace(_ clientSurfaceID: UInt64) -> SurfaceColorSpace {
        clientColorSpaces[clientSurfaceID]?.space ?? .sRGB
    }

    /// Drop an output's geometry (the backend detached it) and its persistent GPU
    /// accumulator, so a removed output leaks neither.
    package func detachOutputGeometry(outputID: UInt64) {
        outputTargets[outputID] = nil
        outputColors[outputID] = nil
        outputHeadrooms[outputID] = nil
        outputGammaRamps[outputID] = nil
        outputScanoutSpaces[outputID] = nil
        outputRootContexts[outputID] = nil
        outputRootLayerIDs[outputID] = nil
        outputsNeedingInitialFrame.remove(outputID)
        outputPresentationLedger.detach(outputID)
        frameDriver?.dropAccumulator(output: outputID)
        directFrames[outputID] = nil
        shownFrameCounts[outputID] = nil
        failFrameCopies(outputID: outputID)
        finishPresentedRevision(store.revision)
    }

    // MARK: - The render loop

    /// Record one frame for `outputID` into the backend-acquired `target` image:
    /// wrap a transient Graphite surface over it, composite the retained tree, and
    /// submit. Returns true when a frame was presented (the backend then scans it
    /// out). Does not flip/present — that is the backend's `present`.
}
