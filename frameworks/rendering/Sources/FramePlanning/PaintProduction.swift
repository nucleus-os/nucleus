package import NucleusGraphics
package import RenderModel

/// One immutable local visual produces a sampleable layer image. The output
/// scale selects its pixel extent. Destination transforms only place the result.
package struct PaintProduction {
    package let layerID: UInt64
    package let revision: UInt64
    package let content: PaintContentStore.Content
    package let width: Int32
    package let height: Int32
    package let localDamage: PaintDamage?

    package init(
        layerID: UInt64, revision: UInt64, content: PaintContentStore.Content,
        scale: Float, localDamage: PaintDamage?
    ) {
        self.layerID = layerID
        self.revision = revision
        self.content = content
        self.localDamage = localDamage
        width = Self.pixelExtent(content.width * scale)
        height = Self.pixelExtent(content.height * scale)
    }

    /// A painting of more pixels than this is kept in tiles, so that showing or
    /// changing a part of it costs that part.
    package static let maximumWholePixels = 2048 * 2048
    package static let tileSide: Int32 = 1024

    /// One tile of a large painting, in the painting's pixels.
    package struct Tile: Hashable, Sendable {
        /// The pixels only this tile draws.
        package let area: RegionRect
        /// The pixels its texture holds: `area`, and the row or column of each
        /// neighbor that filtering blends in at the seam.
        package let held: RegionRect
    }

    /// The tiles that hold `shown`, a part of the painting as fractions of its
    /// size; nil where one texture holds the painting whole.
    package func tiles(showing shown: PlanRect?) -> [Tile]? {
        guard let shown, Int(width) * Int(height) > Self.maximumWholePixels else { return nil }
        func range(_ start: Float, _ length: Float, _ extent: Int32) -> ClosedRange<Int32> {
            let last = (extent - 1) / Self.tileSide
            // A pixel more on each side, for a painting between pixels.
            let from = Double(start) * Double(extent) - 1
            let to = Double(start + length) * Double(extent) + 1
            let side = Double(Self.tileSide)
            let first = Int32(min(max((from / side).rounded(.down), 0), Double(last)))
            let end = Int32(min(max((to / side).rounded(.down), 0), Double(last)))
            return first...max(first, end)
        }
        let bounds = RegionRect(x: 0, y: 0, width: width, height: height)
        var tiles: [Tile] = []
        for row in range(shown.y, shown.h, height) {
            for column in range(shown.x, shown.w, width) {
                let x = column * Self.tileSide
                let y = row * Self.tileSide
                let side = Self.tileSide
                guard
                    let area = RegionRect(x: x, y: y, width: side, height: side)
                        .intersection(bounds),
                    let held = RegionRect(x: x - 1, y: y - 1, width: side + 2, height: side + 2)
                        .intersection(bounds)
                else { continue }
                tiles.append(Tile(area: area, held: held))
            }
        }
        return tiles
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
