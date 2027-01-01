package import BitmeadowGraphics

/// One immutable local visual produces a sampleable layer image, drawn at
/// exactly the output's scale. Its pixels are those the painting is shown
/// over, or the nearest where it lies between pixels or is stretched.
/// Destination transforms only place the result.
package struct PaintProduction {
    package let layerID: UInt64
    package let revision: UInt64
    package let content: PaintContentStore.Content
    package let scale: Double
    /// The whole pixels the painting is shown over; nil where it lies between
    /// them.
    package let extent: PixelSize?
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
        self.extent = extent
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

    /// Keep the same rasterizer when a small ink image replaces a
    /// standalone cell. Processor pages and recordings can round differently.
    package static func fitsPage(width: Int32, height: Int32) -> Bool {
        width > 0 && height > 0 && max(width, height) <= 1024
            && UInt64(width) * UInt64(height) <= 1 << 17
    }
    package static let tileSide: Int32 = 1024
    /// Smaller tiles save nothing of a painting that shows whole and changes
    /// everywhere, and each command is drawn again in every tile it reaches.
    /// Its tiles are as large as this allows, and alike. An image of all of it
    /// would have the painter keep several samples of as many pixels.
    package static let largeTileSide: Int32 = 2048

    /// One tile of a large painting, in the painting's pixels.
    package struct Tile: Hashable, Sendable {
        /// The pixels only this tile draws.
        package let area: RegionRect
        /// The pixels its texture holds: `area`, and the row or column of each
        /// neighbor that filtering blends in at the seam.
        package let held: RegionRect

        /// Where a painting of `width` by `height` pixels that lies over
        /// `whole` has the pixels the tile holds, and where to cut them.
        ///
        /// Each tile fills whole pixels up to its neighbors', so no seam shows,
        /// faded or between pixels. The painting's own edges are not cut, which
        /// keeps their antialiasing.
        package func placed(
            over whole: PlanRect, width: Int32, height: Int32
        ) -> (held: PlanRect, cut: PlanRect) {
            let sx = whole.w / Float(width)
            let sy = whole.h / Float(height)
            let left = area.x == 0 ? whole.x - 1 : whole.x + Float(area.x) * sx
            let top = area.y == 0 ? whole.y - 1 : whole.y + Float(area.y) * sy
            let right =
                area.x + area.width == width
                ? whole.x + whole.w + 1 : whole.x + Float(area.x + area.width) * sx
            let bottom =
                area.y + area.height == height
                ? whole.y + whole.h + 1 : whole.y + Float(area.y + area.height) * sy
            return (
                PlanRect(
                    x: whole.x + Float(held.x) * sx, y: whole.y + Float(held.y) * sy,
                    w: Float(held.width) * sx, h: Float(held.height) * sy),
                PlanRect(x: left, y: top, w: right - left, h: bottom - top)
            )
        }
    }

    /// The tiles that hold `shown`, a part of the painting as fractions of its
    /// size; nil where one texture holds the painting whole. They are `large`
    /// for a painting that changes everywhere.
    package func tiles(showing shown: PlanRect?, large: Bool = false) -> [Tile]? {
        guard let shown, Int(width) * Int(height) > Self.maximumWholePixels else { return nil }
        func side(_ extent: Int32) -> Int32 {
            guard large else { return Self.tileSide }
            let count = (extent - 1) / Self.largeTileSide + 1
            return (extent - 1) / count + 1
        }
        let (tileWidth, tileHeight) = (side(width), side(height))
        func range(
            _ start: Float, _ length: Float, _ extent: Int32, _ side: Int32
        ) -> ClosedRange<Int32> {
            let last = (extent - 1) / side
            // A pixel more on each side, for a painting between pixels.
            let from = Double(start) * Double(extent) - 1
            let to = Double(start + length) * Double(extent) + 1
            let side = Double(side)
            let first = Int32(min(max((from / side).rounded(.down), 0), Double(last)))
            let end = Int32(min(max((to / side).rounded(.down), 0), Double(last)))
            return first...max(first, end)
        }
        let bounds = RegionRect(x: 0, y: 0, width: width, height: height)
        var tiles: [Tile] = []
        for row in range(shown.y, shown.h, height, tileHeight) {
            for column in range(shown.x, shown.w, width, tileWidth) {
                let x = column * tileWidth
                let y = row * tileHeight
                guard
                    let area = RegionRect(x: x, y: y, width: tileWidth, height: tileHeight)
                        .intersection(bounds),
                    let held = RegionRect(
                        x: x - 1, y: y - 1, width: tileWidth + 2, height: tileHeight + 2
                    ).intersection(bounds)
                else { continue }
                tiles.append(Tile(area: area, held: held))
            }
        }
        return tiles
    }

    static func pixelExtent(_ value: Double) -> Int32 {
        if !value.isFinite || value <= 1 { return 1 }
        return Int32(min(value.rounded(), Double(Int32.max)))
    }
}

extension RenderRect {
    /// The pixels of a painting at `scale` that differ when only what is drawn
    /// inside the rectangle, in the painting's units, does.
    ///
    /// Whoever names the rectangle knows its own geometry and not the pixels,
    /// so this adds what drawing reaches past it: edges that move to whole
    /// pixels, less than one away, and antialiasing, which colors the pixel
    /// beyond an edge even where the edge lies between two.
    package func paintedPixels(at scale: Float) -> PlanRect {
        let left = (x * scale).rounded(.down) - 1
        let top = (y * scale).rounded(.down) - 1
        return PlanRect(
            x: left, y: top, w: ((x + w) * scale).rounded(.up) + 1 - left,
            h: ((y + h) * scale).rounded(.up) + 1 - top)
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
    /// What moves the painting's far edges, and its rules, to whole pixels.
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
            // Its rules keep whole pixels of thickness while it moves.
            edges = PaintEdges(of: content, stretchedBy: SIMD2(scaleX, scaleY))
        }
    }

    /// Snapping the same bounds gives at most two adjacent sizes per axis.
    /// TextureQuad.placing clips the larger run at smaller uses. Check both
    /// against the original bounds so successive uses cannot drift by a pixel each.
    static func canShareGlyphs(
        _ held: PixelSize?, _ next: PixelSize?,
        of painting: PaintContentStore.Registration?, scale: Double
    ) -> Bool {
        if held == next { return true }
        guard let painting else { return false }
        func native(_ size: PixelSize?) -> Bool {
            guard let size, let width = Int32(exactly: size.width),
                let height = Int32(exactly: size.height)
            else { return false }
            return fits(width, painting.content.width, scale)
                && fits(height, painting.content.height, scale)
        }
        return native(held) && native(next)
    }

    /// Whether `pixels` are the whole pixels nearest the edges of `length` at
    /// `scale`, and no stretching of it.
    static func fits(_ pixels: Int32, _ length: Float, _ scale: Double) -> Bool {
        scale > 0 && abs(Double(pixels) - Double(length) * scale) < 1
    }
}

/// Where a painting's straight lines lie on its pixels.
///
/// What meets the painting's far edges moves to those of its last whole
/// pixel, less than one away, so neighbors meet without a blended seam. A
/// line one point thick or less, a rectangle's stroke and an image move to
/// whole pixels too. They are measured from the nearer of the painting's two
/// edges, so equal insets on opposite sides stay equal.
package struct PaintEdges: Equatable, Sendable {
    /// The painting's own size.
    let size: SIMD2<Float>
    /// The size, in its units, that its pixels hold.
    let reach: SIMD2<Float>
    /// The pixels of one unit.
    let scale: SIMD2<Float>

    /// A painting over whole pixels; nil without a scale.
    package init?(
        of content: PaintContentStore.Content, width: Int32, height: Int32, scale: Double
    ) {
        guard scale > 0 else { return nil }
        size = SIMD2(content.width, content.height)
        reach = SIMD2(Float(Double(width) / scale), Float(Double(height) / scale))
        self.scale = SIMD2(repeating: Float(scale))
    }

    /// A painting between pixels; nil where it is stretched to nothing.
    init?(of content: PaintContentStore.Content, stretchedBy scale: SIMD2<Float>) {
        guard scale.x > 0, scale.y > 0 else { return nil }
        size = SIMD2(content.width, content.height)
        reach = size
        self.scale = scale
    }

    /// The edges in the space of a command drawn through `transform`; nil
    /// where that turns or mirrors it, so its sides are not the painting's.
    package func local(to transform: PaintTransform?) -> Local? {
        let transform = transform ?? PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
        guard transform.b == 0, transform.c == 0, transform.a > 0, transform.d > 0 else {
            return nil
        }
        return Local(
            x: Axis(
                size: size.x, reach: reach.x, scale: scale.x, offset: transform.tx,
                factor: transform.a),
            y: Axis(
                size: size.y, reach: reach.y, scale: scale.y, offset: transform.ty,
                factor: transform.d))
    }

    package struct Local {
        package let x: Axis
        package let y: Axis

        /// Move a command's rectangle to the pixels it is drawn over.
        package func align(_ command: inout PaintCommand) {
            var across = Span(start: command.x, length: command.w)
            var down = Span(start: command.y, length: command.h)
            switch command.kind {
            case .path, .clipPath, .textLayout, .save, .restore: return
            case .rect where command.stroke, .roundedRect where command.stroke:
                // The outer edges and the thickness are whole pixels, so all
                // four sides are as thick and none is a blend.
                let width = command.strokeWidth
                guard width > 0, abs(x.pixels - y.pixels) < 1 / 1024 else { return }
                let aligned = x.thickness(width)
                func outline(_ span: Span, _ axis: Axis) -> Span {
                    let outer = axis.nearest(
                        Span(start: span.start - width / 2, length: span.length + width))
                    return Span(start: outer.start + aligned / 2, length: outer.length - aligned)
                }
                across = outline(across, x)
                down = outline(down, y)
                guard across.length > 0, down.length > 0 else { return }
                if command.radius > 0 {
                    command.radius = max(command.radius + (width - aligned) / 2, 0)
                }
                command.strokeWidth = aligned
            case .image where command.blurSigma == 0:
                across = x.nearest(across)
                down = y.nearest(down)
            case .rect where command.blurSigma == 0 && (x.isRule(across) || y.isRule(down)):
                across = x.isRule(across) ? x.rule(across) : x.nearest(across)
                down = y.isRule(down) ? y.rule(down) : y.nearest(down)
            case .rect, .roundedRect, .image:
                across.length = max(x.edge(across.end) - across.start, 0)
                down.length = max(y.edge(down.end) - down.start, 0)
            }
            (command.x, command.w) = (across.start, across.length)
            (command.y, command.h) = (down.start, down.length)
        }
    }

    /// One axis of a command's own space.
    package struct Axis {
        let size: Float
        let reach: Float
        let scale: Float
        /// A command's `value` lies at `value * factor + offset`.
        let offset: Float
        let factor: Float

        /// The pixels of one unit of the command's space.
        package var pixels: Float { factor * scale }

        /// `value`, moved to the last pixel's edge if it meets the far edge.
        package func edge(_ value: Float) -> Float {
            abs(value - (size - offset) / factor) < PaintCommand.edgeTolerance
                ? (reach - offset) / factor : value
        }

        /// The boundary between pixels nearest `value`.
        package func nearest(_ value: Float) -> Float {
            let position = value * factor + offset
            let whole =
                position > size / 2
                ? reach - PixelGrid.nearest((size - position) * scale) / scale
                : PixelGrid.nearest(position * scale) / scale
            return (whole - offset) / factor
        }

        /// The pixels nearest a span's two edges: at least one.
        package func nearest(_ span: Span) -> Span {
            let start = nearest(span.start)
            return Span(start: start, length: max(nearest(span.end) - start, 1 / pixels))
        }

        /// The length of the whole pixels a line `length` thick is drawn with.
        package func thickness(_ length: Float) -> Float {
            PixelGrid.wholeWidth(length * pixels) / pixels
        }

        /// Whether a span is a rule: no thicker than one point.
        package func isRule(_ span: Span) -> Bool {
            span.length > 0 && span.length * factor <= 1
        }

        /// The whole pixels a rule is drawn with, inside the painting.
        package func rule(_ span: Span) -> Span {
            let length = thickness(span.length)
            let middle = (span.start + span.length / 2) * factor + offset
            return middle > size / 2
                ? Span(start: nearest(span.end) - length, length: length)
                : Span(start: nearest(span.start), length: length)
        }
    }

    package struct Span {
        package var start: Float
        package var length: Float
        package var end: Float { start + length }

        package init(start: Float, length: Float) {
            self.start = start
            self.length = length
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
