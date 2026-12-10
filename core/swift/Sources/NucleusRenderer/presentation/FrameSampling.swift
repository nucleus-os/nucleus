package import NucleusRenderModel
package import NucleusTypes

/// The client surfaces one output's frame samples, read from the same frame
/// plan a render device records. A presentation backend without a render
/// device reports these as the frame's sampled commits, so presentation
/// feedback and frame callbacks follow exactly what a frame would show.
package enum FrameSampling {
    /// The client surface ids, in presentation order, that a frame of
    /// `tree` for the output at `logicalRect` samples.
    ///
    /// - Parameter lockContexts: While the session is locked, the contexts
    ///   the output may show; `nil` composes the whole tree.
    package static func clientSurfaceIDs(
        tree: LayerTree,
        outputID: UInt64,
        logicalRect: GlobalLogicalRect,
        pixelSize: OutputPixelSize,
        fractionalScale: Double,
        lockContexts: Set<ContextID>?
    ) -> [UInt64] {
        let target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: outputID,
                logicalRect: logicalRect,
                pixelSize: pixelSize,
                fractionalScale: fractionalScale))
        let plan = PresentationWalk.buildFramePlan(
            tree: tree,
            target: target,
            frame: FrameInfo(
                outputId: outputID, width: pixelSize.width, height: pixelSize.height,
                scale: Float(fractionalScale)),
            lockContexts: lockContexts)
        return plan.resourceSummary.clientSurfaceIDs
    }
}
