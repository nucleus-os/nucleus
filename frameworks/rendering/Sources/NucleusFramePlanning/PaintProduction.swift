package import NucleusGraphics
package import NucleusRenderModel

/// One immutable local visual produces a sampleable layer image. The output
/// scale selects its pixel extent. Destination transforms only place the result.
package struct PaintProduction {
    package let layerID: UInt64
    package let revision: UInt64
    package let content: PaintContentStore.Content
    package let width: Int32
    package let height: Int32
    package let localDamage: RenderRect?

    package init(
        layerID: UInt64, revision: UInt64, content: PaintContentStore.Content,
        scale: Float, localDamage: RenderRect?
    ) {
        self.layerID = layerID
        self.revision = revision
        self.content = content
        self.localDamage = localDamage
        width = Self.pixelExtent(content.width * scale)
        height = Self.pixelExtent(content.height * scale)
    }

    private static func pixelExtent(_ value: Float) -> Int32 {
        if !value.isFinite || value <= 1 { return 1 }
        let rounded = value.rounded(.up)
        if rounded >= Float(Int32.max) { return Int32.max }
        return Int32(rounded)
    }
}

extension FramePaintRequest {
    package func production(content: PaintContentStore.Content, scale: Float) -> PaintProduction {
        PaintProduction(
            layerID: layerID, revision: reference.handle.raw, content: content,
            scale: scale, localDamage: localDamage)
    }
}

/// An image's role is specific to each draw. Repeated uses share the same
/// dependency but may read different channels.
package enum PaintSample: Equatable {
    case image(UInt64)
    case coverage(UInt64)
    case text(UInt64)
}

extension PaintCommand {
    package var sample: PaintSample? {
        switch kind {
        case .image: tintsImage ? .coverage(imageHandle) : .image(imageHandle)
        case .textLayout: .text(textLayoutHandle)
        default: nil
        }
    }
}
