package import RenderModel
package import NucleusPresentation
package import NucleusWindowing

/// One appearance in output pixels. A missing source rectangle maps
/// the entire image onto the destination. A backdrop can depend on
/// pixels with no directly visible area.
package struct FrameContribution: Sendable, Equatable {
    package enum Path: Sendable { case sampled, retained, direct }
    package let clientSurfaceID: UInt64
    package let layerID: UInt64?
    package let source: RenderRect?
    package let destination: RenderRect
    package let visible: Region
    package let backdropInput: Bool
    package var path: Path
    /// The producer's generation of the content the frame read, where the
    /// producer named one. A surface can already hold newer content that
    /// the frame did not read. Nil from a backend that reads none.
    package var content: UInt64?

    package init(
        clientSurfaceID: UInt64, layerID: UInt64?, source: RenderRect?, destination: RenderRect,
        visible: Region, backdropInput: Bool, path: Path
    ) {
        self.clientSurfaceID = clientSurfaceID
        self.layerID = layerID
        self.source = source
        self.destination = destination
        self.visible = visible
        self.backdropInput = backdropInput
        self.path = path
    }

    package static func direct(
        clientSurfaceID: UInt64, content: UInt64?, width: UInt32, height: UInt32
    ) -> Self {
        var contribution = Self(
            clientSurfaceID: clientSurfaceID, layerID: nil, source: nil,
            destination: RenderRect(x: 0, y: 0, w: Float(width), h: Float(height)),
            visible: Region(
                RegionRect(
                    x: 0, y: 0, width: Int32(clamping: width), height: Int32(clamping: height))),
            backdropInput: false, path: .direct)
        contribution.content = content
        return contribution
    }
}

/// Explicit presentation bounds frozen with a scene. A surface can contribute
/// several views, or the renderer can still be using an older upload.
package struct PresentationBounds: Sendable {
    private var entries: [UInt64: (content: UInt64, earliestNs: UInt64)] = [:]

    package init() {}

    package mutating func include(clientSurfaceID: UInt64, content: UInt64, earliestNs: UInt64) {
        entries[clientSurfaceID] = (content, earliestNs)
    }

    package func earliestNs(for contributions: [FrameContribution]) -> UInt64? {
        guard !entries.isEmpty else { return nil }
        var latest: UInt64?
        for view in contributions {
            guard let entry = entries[view.clientSurfaceID], view.content == entry.content else {
                continue
            }
            latest = max(latest ?? 0, entry.earliestNs)
        }
        return latest
    }
}

/// The same plan supplies visible contributions to a device-free backend.
package enum FrameSampling {
    /// Appearances in presentation order, including mirrors.
    ///
    /// - Parameter lockContexts: While the session is locked, the contexts
    ///   the output may show; `nil` composes the whole tree.
    package static func contributions(
        tree: LayerTree,
        outputID: UInt64,
        logicalRect: GlobalLogicalRect,
        pixelSize: OutputPixelSize,
        fractionalScale: Double,
        lockContexts: Set<ContextID>?
    ) -> [FrameContribution] {
        plan(
            tree: tree, outputID: outputID, logicalRect: logicalRect, pixelSize: pixelSize,
            fractionalScale: fractionalScale, lockContexts: lockContexts
        ).clientDraws.map(\.view)
    }

    /// Evaluate the whole tree independently of the incremental scene index.
    package static func plan(
        tree: LayerTree, outputID: UInt64, logicalRect: GlobalLogicalRect,
        pixelSize: OutputPixelSize, fractionalScale: Double, lockContexts: Set<ContextID>?
    ) -> FramePlan {
        let target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: outputID,
                logicalRect: logicalRect,
                pixelSize: pixelSize,
                fractionalScale: fractionalScale))
        return PresentationWalk.buildFramePlan(
            tree: tree,
            target: target,
            frame: FrameInfo(
                outputId: outputID, width: pixelSize.width, height: pixelSize.height,
                scale: Float(fractionalScale)),
            lockContexts: lockContexts)
    }
}
