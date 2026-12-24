package import NucleusGraphics
package import RenderModel

/// One immutable local visual produces a sampleable layer image, drawn at
/// exactly the output's scale. Its pixels are those the painting is shown
/// over, or the nearest where it lies between pixels or is stretched.
/// Destination transforms only place the result.
package struct PaintProduction {
    package let layerID: UInt64
    package let revision: UInt64
    package let content: PaintContentStore.Content
    package let scale: Double
    package let width: Int32
    package let height: Int32
    package let localDamage: PaintDamage?

    package init(
        layerID: UInt64, revision: UInt64, content: PaintContentStore.Content,
        scale: Double, extent: PixelSize? = nil, localDamage: PaintDamage?
    ) {
        self.layerID = layerID
        self.revision = revision
        self.content = content
        self.scale = scale
        self.localDamage = localDamage
        func pixels(_ shown: UInt32?, _ length: Float) -> Int32 {
            if let shown = shown.flatMap(Int32.init(exactly:)),
                PaintPlacement.fits(shown, length, scale)
            {
                return max(shown, 1)
            }
            return Self.pixelExtent(Double(length) * scale)
        }
        width = pixels(extent?.width, content.width)
        height = pixels(extent?.height, content.height)
    }

    /// What moves the painting's far edges to those of the texture.
    package var edges: PaintEdges? {
        PaintEdges(of: content, width: width, height: height, scale: scale)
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

    private static func pixelExtent(_ value: Double) -> Int32 {
        if !value.isFinite || value <= 1 { return 1 }
        return Int32(min(value.rounded(), Double(Int32.max)))
    }
}

extension FramePaintRequest {
    package func production(content: PaintContentStore.Content, scale: Double) -> PaintProduction {
        PaintProduction(
            layerID: layerID, revision: reference.handle.raw, content: content,
            scale: scale, extent: extent, localDamage: localDamage)
    }
}

/// How a painting's commands reach the pixels of the place that shows it.
///
/// On whole pixels it is drawn at exactly the output's scale, so text and
/// curves keep their proportions, and only what meets its far edges reaches
/// the last pixel. Anywhere else, moving or resized, it is stretched to fit.
package struct PaintPlacement: Equatable, Sendable {
    /// Where the whole painting lies.
    package let area: PlanRect
    package let scaleX: Float
    package let scaleY: Float
    /// What moves the painting's far edges; nil where they lie on `area`'s.
    package let edges: PaintEdges?

    package init(of content: PaintContentStore.Content, over whole: PlanRect, scale: Double) {
        if let pixels = whole.wholePixels,
            Self.fits(pixels.width, content.width, scale),
            Self.fits(pixels.height, content.height, scale)
        {
            area = PlanRect(
                x: Float(pixels.x), y: Float(pixels.y), w: Float(pixels.width),
                h: Float(pixels.height))
            scaleX = Float(scale)
            scaleY = Float(scale)
            edges = PaintEdges(
                of: content, width: pixels.width, height: pixels.height, scale: scale)
        } else {
            area = whole
            scaleX = content.width > 0 ? whole.w / content.width : 1
            scaleY = content.height > 0 ? whole.h / content.height : 1
            edges = nil
        }
    }

    /// Whether `pixels` are the whole pixels nearest the edges of `length` at
    /// `scale`, and no stretching of it.
    static func fits(_ pixels: Int32, _ length: Float, _ scale: Double) -> Bool {
        scale > 0 && abs(Double(pixels) - Double(length) * scale) < 1
    }
}

/// Moves what meets a painting's far edges to the edges of its last whole
/// pixels, less than one away, so neighbors meet without a blended seam.
package struct PaintEdges: Equatable, Sendable {
    /// The painting's own size.
    let size: SIMD2<Float>
    /// The size, in its units, that its pixels hold.
    let reach: SIMD2<Float>

    /// Nil where the pixels hold exactly the painting.
    package init?(
        of content: PaintContentStore.Content, width: Int32, height: Int32, scale: Double
    ) {
        guard scale > 0 else { return nil }
        size = SIMD2(content.width, content.height)
        reach = SIMD2(Float(Double(width) / scale), Float(Double(height) / scale))
        let moved = reach - size
        if abs(moved.x) < Self.tolerance, abs(moved.y) < Self.tolerance { return nil }
    }

    private static let tolerance: Float = 1 / 256

    /// The edges in the space of a command drawn through `transform`; nil
    /// where that turns or mirrors it, so its sides are not the painting's.
    package func local(to transform: PaintTransform?) -> Local? {
        guard let transform else { return Local(from: size, to: reach) }
        guard transform.b == 0, transform.c == 0, transform.a > 0, transform.d > 0 else {
            return nil
        }
        let offset = SIMD2(transform.tx, transform.ty)
        let scale = SIMD2(transform.a, transform.d)
        return Local(from: (size - offset) / scale, to: (reach - offset) / scale)
    }

    package struct Local {
        let from: SIMD2<Float>
        let to: SIMD2<Float>

        package func x(_ value: Float) -> Float {
            abs(value - from.x) < PaintEdges.tolerance ? to.x : value
        }

        package func y(_ value: Float) -> Float {
            abs(value - from.y) < PaintEdges.tolerance ? to.y : value
        }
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
