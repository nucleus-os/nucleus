import BitmeadowGraphics
@testable import RenderModel
import Testing

/// Which part of a client's buffer each part of the display shows. Every
/// expected value is worked out by hand from the size of the buffer and of the
/// window, because every renderer, and the redraw that repairs are judged
/// against, shares the lowering.
@Suite struct TextureMappingTests {
    /// Display pixels to one buffer pixel in `magnified`.
    static let magnification: Float = 128

    /// A 16 × 8 picture over 2048 × 1024 display pixels, of which `clip`
    /// shows some.
    static func magnified(
        clip: LogicalRect, transform: BufferTransform = .none, layerIsScaled: Bool = false
    ) throws -> TextureQuad {
        let size = Bounds(w: 2048, h: 1024)
        return try lowered(
            buffer: transform.swapsAxes ? (8, 16) : (16, 8), transform: transform,
            size: size, bounds: layerIsScaled ? Bounds(w: 16, h: 8) : size, clip: clip)
    }

    static func lowered(
        buffer: (width: Double, height: Double), origin: (x: Double, y: Double) = (0, 0),
        transform: BufferTransform = .none, size: Bounds, bounds: Bounds? = nil, clip: LogicalRect
    ) throws -> TextureQuad {
        let rect = LogicalRect(x: 0, y: 0, width: Double(size.w), height: Double(size.h))
        let target = RenderTarget(
            outputId: 1, logicalRect: rect,
            pixelSize: PixelSize(width: UInt32(size.w), height: UInt32(size.h)), scale: 1,
            fractionalScale: 1, overlayUsableArea: UsableArea())
        let bounds = bounds ?? size
        return try #require(
            lowerTextureQuad(
                target,
                LayerInput(
                    layerId: 1, bounds: bounds,
                    parentMatrix: M44.identity, worldMatrix: M44.identity,
                    clip: .rect(RoundedClip(rect: clip)), layerRect: rect, visibleRect: rect,
                    combinedOpacity: 1),
                TextureContent(
                    texture: PlanTextureHandle(raw: 1), kind: .waylandExternal, role: .content,
                    srcOriginX: origin.x, srcOriginY: origin.y, srcWidth: buffer.width,
                    srcHeight: buffer.height, transform: transform, logicalSize: bounds)))
    }

    static func isNear(_ a: PlanRect?, _ b: PlanRect) -> Bool {
        guard let a else { return false }
        return abs(a.x - b.x) < 1e-5 && abs(a.y - b.y) < 1e-5 && abs(a.w - b.w) < 1e-5
            && abs(a.h - b.h) < 1e-5
    }

    /// One display pixel of a buffer pixel spread over 128 shows a 128th of
    /// it, at the picture's edges as in its middle.
    @Test(arguments: [0, 1, 1000, 2047], [0, 1, 511, 1023])
    func oneDisplayPixelShowsItsShareOfAMagnifiedBuffer(column: Int, row: Int) throws {
        let clip = LogicalRect(x: Double(column), y: Double(row), width: 1, height: 1)
        let share = 1 / Self.magnification
        for layerIsScaled in [false, true] {
            let quad = try Self.magnified(clip: clip, layerIsScaled: layerIsScaled)
            #expect(quad.dst == PlanRect(x: Float(column), y: Float(row), w: 1, h: 1))
            #expect(
                quad.src
                    == PlanRect(x: Float(column) * share, y: Float(row) * share, w: share, h: share)
            )
        }
    }

    /// The picture's top left pixel, wherever each transform stored it: a
    /// mirroring left to right first, then quarter turns counter-clockwise.
    @Test func aTurnedBufferShowsTheShareOfItsOwnCorner() throws {
        let share = 1 / Self.magnification
        let corners: [(BufferTransform, x: Float, y: Float)] = [
            (.none, 0, 0), (.quarter, 0, 16 - share), (.half, 16 - share, 8 - share),
            (.threeQuarters, 8 - share, 0), (.mirrored, 16 - share, 0), (.mirroredQuarter, 0, 0),
            (.mirroredHalf, 0, 8 - share), (.mirroredThreeQuarters, 8 - share, 16 - share),
        ]
        for (transform, x, y) in corners {
            let quad = try Self.magnified(
                clip: LogicalRect(x: 0, y: 0, width: 1, height: 1), transform: transform)
            #expect(quad.src == PlanRect(x: x, y: y, w: share, h: share), "\(transform)")
            // All of it is all of the buffer, whichever way up.
            let whole = try Self.magnified(
                clip: LogicalRect(x: 0, y: 0, width: 2048, height: 1024), transform: transform)
            #expect(
                whole.src
                    == (transform.swapsAxes
                        ? PlanRect(x: 0, y: 0, w: 8, h: 16) : PlanRect(x: 0, y: 0, w: 16, h: 8)),
                "\(transform)")
        }
    }

    /// A clip far narrower than a pixel shows as little of the buffer.
    @Test func aNarrowClipShowsAsLittleOfTheBuffer() throws {
        let quad = try Self.lowered(
            buffer: (100, 100), size: Bounds(w: 100, h: 100),
            clip: LogicalRect(x: 10.004, y: 49.997, width: 0.004, height: 0.006))
        #expect(Self.isNear(quad.src, PlanRect(x: 10.004, y: 49.997, w: 0.004, h: 0.006)))
    }

    /// A client crops its buffer where it likes, and a crop close to a whole
    /// pixel is still where the client put it.
    @Test func aCropStaysWhereTheClientPutIt() throws {
        let size = Bounds(w: 1001, h: 2002)
        let whole = try Self.lowered(
            buffer: (10.01, 20.02), origin: (3.995, 7.003), size: size,
            clip: LogicalRect(x: 0, y: 0, width: 1001, height: 2002))
        #expect(Self.isNear(whole.src, PlanRect(x: 3.995, y: 7.003, w: 10.01, h: 20.02)))
        // A hundred display pixels to one of the buffer's.
        let part = try Self.lowered(
            buffer: (10.01, 20.02), origin: (3.995, 7.003), size: size,
            clip: LogicalRect(x: 1, y: 1999, width: 1, height: 2))
        #expect(Self.isNear(part.src, PlanRect(x: 4.005, y: 26.993, w: 0.01, h: 0.02)))
    }

    /// Ink that a cell places keeps its own size. It starts whole pixels
    /// from the cell's origin, where its anchor puts it across the whole
    /// points of the width the cell was given, which the cell's pixels
    /// round away. Each expected origin is worked out by hand.
    @Test func anchoredInkLiesWhereItsAnchorPutsItAcrossTheGivenWidth() {
        // 100.9 points at 1.2 pixels a point cover 121 whole pixels.
        let cell = TextureQuad(
            role: .paint, dst: PlanRect(x: 10, y: 20, w: 121, h: 30), paintWidth: 100.9,
            src: nil, alpha: 1)
        func origin(_ anchor: PaintAnchor, of quad: TextureQuad = cell) -> PlanRect {
            let placed = quad.placing(
                width: 42, height: 17, anchor: PlacedAnchor(anchor, scale: 1.2))
            #expect(placed.isCut)
            return placed.mapping.destination
        }
        // A line 34.5 points long: at the left edge, centered in 100
        // points at 32.75, which is pixel 39.3, and ending at 100 points,
        // from 65.5, which is pixel 78.6.
        #expect(origin(PaintAnchor()) == PlanRect(x: 10, y: 20, w: 42, h: 17))
        #expect(
            origin(PaintAnchor(unit: 0.5, offset: -17.25)) == PlanRect(x: 49, y: 20, w: 42, h: 17))
        #expect(origin(PaintAnchor(unit: 1, offset: -34.5)) == PlanRect(x: 89, y: 20, w: 42, h: 17))
        // A cell narrower than the line starts it before its own edge:
        // 20 points center it at -7.25, which is pixel -8.7.
        var narrow = cell
        narrow.dst = PlanRect(x: 10, y: 20, w: 24, h: 30)
        narrow.paintWidth = 20
        #expect(
            origin(PaintAnchor(unit: 0.5, offset: -17.25), of: narrow)
                == PlanRect(x: 1, y: 20, w: 42, h: 17))
        // A drawing that fills its cell takes the cell's own mapping.
        #expect(cell.placing(width: 121, height: 30).mapping.destination == cell.dst)
    }
}
