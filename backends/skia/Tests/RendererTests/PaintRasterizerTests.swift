@testable import RenderModel
import SkiaGraphiteBridge
import BitmeadowGraphics
import Testing

@testable import Renderer

private enum PaintFixtureResources {
    case none
    case redImage(handle: UInt64)
    case runtimeEffect(handle: UInt64, source: String)
}

/// Owns every Skia value for the duration of the synchronous draw and copies
/// readback bytes into Swift-owned storage before the surface is destroyed.
@safe private func renderPaintFixture(
    width: Int32,
    height: Int32,
    commands: [PaintCommand],
    payload: [UInt8],
    scaleX: Float = 1,
    scaleY: Float = 1,
    resources: PaintFixtureResources = .none
) -> [UInt8] {
    let surface = unsafe bitmeadow.skia.makeRasterSurface(width, height)
    guard unsafe surface.isValid() else { return [] }
    let canvas = unsafe surface.getCanvas()
    var clear = bitmeadow.skia.Color()
    clear.r = 0
    clear.g = 0
    clear.b = 0
    clear.a = 1
    unsafe canvas.clear(clear)

    switch resources {
    case .none:
        unsafe PaintRasterizer.draw(
            commands: commands, payload: payload, onto: canvas,
            scaleX: scaleX, scaleY: scaleY,
            resolveImage: { _ in nil }, resolveEffect: { _ in nil })
    case .redImage(let handle):
        let imageSurface = unsafe bitmeadow.skia.makeRasterSurface(2, 2)
        var red = bitmeadow.skia.Color()
        red.r = 1
        red.a = 1
        unsafe imageSurface.getCanvas().clear(red)
        let image = unsafe imageSurface.snapshotImage()
        unsafe PaintRasterizer.draw(
            commands: commands, payload: payload, onto: canvas,
            scaleX: scaleX, scaleY: scaleY,
            resolveImage: { candidate in
                candidate == handle ? unsafe image : nil
            },
            resolveEffect: { _ in nil })
    case .runtimeEffect(let handle, let source):
        let sourceBytes = Array(source.utf8)
        let effect = bitmeadow.skia.makeRuntimeEffect(sourceBytes.span)
        unsafe PaintRasterizer.draw(
            commands: commands, payload: payload, onto: canvas,
            scaleX: scaleX, scaleY: scaleY,
            resolveImage: { _ in nil },
            resolveEffect: { candidate in
                candidate == handle ? effect : nil
            })
    }

    var pixels = [UInt8](repeating: 0, count: Int(width * height) * 4)
    var pixelSpan = pixels.mutableSpan
    let copied = unsafe surface.readPixelsRGBA(&pixelSpan, Int32(width * 4))
    return copied ? pixels : []
}

/// Pixel coverage for the decode half of the paint pipeline.
///
/// The encoder (`PaintPayload.append`, driven by `GraphicsContext`) and the
/// Skia façade are each tested on their own. This is the seam between them —
/// payload decode, point scaling, and shading construction — where the two
/// sides can disagree without anything crashing: a transposed index yields a
/// plausible wrong picture, and a producer test that only checks for a non-nil
/// texture handle would still pass.
///
/// Runs on a CPU raster surface, so no GPU or Graphite recorder is involved.
@Suite struct PaintRasterizerTests {
    // MARK: - Harness

    private func render(
        width: Int32, height: Int32,
        commands: [PaintCommand],
        payload: [UInt8],
        scaleX: Float = 1, scaleY: Float = 1,
        resources: PaintFixtureResources = .none
    ) -> [UInt8] {
        renderPaintFixture(
            width: width, height: height,
            commands: commands, payload: payload,
            scaleX: scaleX, scaleY: scaleY, resources: resources)
    }

    private func pixel(
        _ pixels: [UInt8], _ x: Int, _ y: Int, width: Int
    ) -> (UInt8, UInt8, UInt8, UInt8) {
        let i = (y * width + x) * 4
        return (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
    }

    /// Encode one path command the way `GraphicsContext` does.
    private func pathCommand(
        verbs: [PaintPathVerb],
        points: [Float],
        into payload: inout [UInt8],
        stroke: Bool = false,
        strokeWidth: Float = 0,
        shading: PaintShading = .color,
        scalars: [Float] = [],
        colors: [Color] = [],
        effectHandle: UInt64 = 0,
        color: Color = Color(r: 1, g: 1, b: 1, a: 1),
        transform: PaintTransform? = nil
    ) -> PaintCommand {
        guard
            let slice = PaintPayload.append(
                to: &payload, verbs: verbs, points: points, scalars: scalars, colors: colors)
        else { preconditionFailure("Invalid paint fixture") }
        return PaintCommand(
            kind: .path, shading: shading,
            x: 0, y: 0, w: 0, h: 0,
            strokeWidth: strokeWidth, color: color,
            effectHandle: effectHandle,
            payloadOffset: slice.offset, payloadLength: slice.length,
            stroke: stroke, antialias: false,
            transform: transform)
    }

    private func rectPath(_ x: Float, _ y: Float, _ w: Float, _ h: Float)
        -> ([PaintPathVerb], [Float])
    {
        (
            [.move, .line, .line, .line, .close],
            [x, y, x + w, y, x + w, y + h, x, y + h]
        )
    }

    // MARK: - Geometry

    /// Five points at 1.5 are seven and a half pixels. What ends with the
    /// painting covers its eighth; what ends before it is not moved.
    @Test func whatMeetsThePaintingsFarEdgesCoversItsLastPixels() throws {
        let white = Color(r: 1, g: 1, b: 1, a: 1)
        let shift = PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 2, ty: 1)
        let whole = PaintCommand(kind: .rect, x: 0, y: 0, w: 5, h: 5, color: white)
        let shifted = PaintCommand(
            kind: .rect, x: 0, y: 0, w: 3, h: 4, color: white, transform: shift)
        var bytes: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 3, 4)
        var path = pathCommand(verbs: verbs, points: points, into: &bytes, transform: shift)
        path.antialias = true
        var clip = path
        clip.kind = .clipPath
        let short = PaintCommand(kind: .rect, x: 0, y: 0, w: 3, h: 3, color: white)
        let edges = try #require(
            PaintEdges(
                of: .init(commands: [], width: 5, height: 5), width: 8, height: 8, scale: 1.5))

        func draw(_ commands: [PaintCommand]) -> [UInt8] {
            let surface = unsafe bitmeadow.skia.makeRasterSurface(8, 8)
            var black = bitmeadow.skia.Color()
            black.a = 1
            unsafe surface.getCanvas().clear(black)
            unsafe PaintRasterizer.draw(
                commands: commands, payload: bytes, onto: surface.getCanvas(),
                scaleX: 1.5, scaleY: 1.5, edges: edges,
                resolveImage: { _ in nil }, resolveEffect: { _ in nil })
            var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
            var span = pixels.mutableSpan
            let read = unsafe surface.readPixelsRGBA(&span, 8 * 4)
            #expect(read)
            return pixels
        }
        for commands in [[whole], [shifted], [path], [clip, whole]] {
            #expect(pixel(draw(commands), 7, 7, width: 8).0 == 255)
        }
        let blended = pixel(draw([short]), 4, 2, width: 8).0
        #expect(blended > 100 && blended < 155)
    }

    /// One-point rules, a border, a focus ring's stroke, a border whose sides
    /// differ and an image, each at a fraction of a point: every pixel is
    /// theirs or the ground's, and each line is as thick on every side.
    @Test(arguments: [1, 1.25, Float(160) / 120, 1.5, 1.75, 2])
    func straightLinesAndImagesCoverWholePixels(scale: Float) throws {
        let white = Color(r: 1, g: 1, b: 1, a: 1)
        let length: Float = 40.4
        let side = Int((length * scale).rounded())
        let one = max(Int(scale.rounded()), 1)
        let two = Int((2 * scale).rounded())
        let edges = try #require(
            PaintEdges(
                of: .init(commands: [], width: length, height: length), width: Int32(side),
                height: Int32(side), scale: Double(scale)))
        let imageSurface = unsafe bitmeadow.skia.makeRasterSurface(2, 2)
        var opaque = bitmeadow.skia.Color()
        (opaque.r, opaque.g, opaque.b, opaque.a) = (1, 1, 1, 1)
        unsafe imageSurface.getCanvas().clear(opaque)
        let image = unsafe imageSurface.snapshotImage()

        /// Which pixels `commands` cover.
        func cover(_ commands: [PaintCommand], _ payload: [UInt8] = []) throws -> [[Bool]] {
            let surface = unsafe bitmeadow.skia.makeRasterSurface(Int32(side), Int32(side))
            var black = bitmeadow.skia.Color()
            black.a = 1
            unsafe surface.getCanvas().clear(black)
            unsafe PaintRasterizer.draw(
                commands: commands, payload: payload, onto: surface.getCanvas(),
                scaleX: scale, scaleY: scale, edges: edges,
                resolveImage: { _ in unsafe image }, resolveEffect: { _ in nil })
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            var span = pixels.mutableSpan
            let read = unsafe surface.readPixelsRGBA(&span, Int32(side * 4))
            try #require(read)
            let blends = stride(from: 0, to: pixels.count, by: 4).count {
                pixels[$0] > 2 && pixels[$0] < 253
            }
            #expect(blends == 0, "\(blends) blended pixels")
            return (0..<side).map { y in (0..<side).map { pixels[(y * side + $0) * 4] > 127 } }
        }
        /// The lengths of the covered runs along a row or a column.
        func runs(_ line: [Bool]) -> [Int] { line.split(separator: false).map(\.count) }
        func column(_ rows: [[Bool]], _ x: Int) -> [Bool] { rows.map { $0[x] } }

        for offset in stride(from: Float(0), to: 38, by: 2.7) {
            let shift = PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 3.3, ty: offset)
            let across = try cover([
                PaintCommand(kind: .rect, x: 0, y: 0.4, w: 20, h: 1, color: white, transform: shift)
            ])
            #expect(runs(column(across, side / 4)) == [one])
            let down = try cover([
                PaintCommand(kind: .rect, x: offset, y: 3.3, w: 1, h: 20, color: white)
            ])
            #expect(runs(down[side / 4]) == [one])
        }

        func border(width: Float) -> PaintCommand {
            PaintCommand(
                kind: .rect, x: width / 2, y: width / 2, w: length - width, h: length - width,
                strokeWidth: width, color: white, stroke: true)
        }
        for (width, pixels) in [(Float(1), one), (2, two)] {
            let rows = try cover([border(width: width)])
            #expect(runs(rows[side / 2]) == [pixels, pixels])
            #expect(runs(column(rows, side / 2)) == [pixels, pixels])
            #expect(rows[0].allSatisfy(\.self) && rows[side - 1].allSatisfy(\.self))
        }

        var bytes: [UInt8] = []
        let outer = rectPath(0, 0, length, length)
        let inner = rectPath(2, 1, length - 3, length - 3)
        var ring = pathCommand(
            verbs: outer.0 + inner.0, points: outer.1 + inner.1, into: &bytes)
        ring.antialias = true
        ring.flags.formUnion([.evenOddFill, .snapsToPixels])
        let rows = try cover([ring], bytes)
        #expect(runs(rows[side / 2]) == [two, one])
        #expect(runs(column(rows, side / 2)) == [one, two])

        for offset in stride(from: Float(0), to: 20, by: 2.7) {
            _ = try cover([
                PaintCommand(kind: .image, x: offset, y: offset / 2, w: 16, h: 16, imageHandle: 1)
            ])
        }
    }

    @Test func localizedReplayPreservesTransformedClipsAndDestinationBlends() {
        var bytes: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 6.5, 8)
        let shift = PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 240, ty: 0)
        var clip = pathCommand(verbs: verbs, points: points, into: &bytes, transform: shift)
        clip.kind = .clipPath
        var erase = pathCommand(verbs: verbs, points: points, into: &bytes, transform: shift)
        erase.blend = .dstOut
        erase.antialias = true
        var commands = (0..<128).map {
            PaintCommand(kind: .rect, x: Float($0 * 8), y: 0, w: 8, h: 8)
        }
        commands += [PaintCommand(kind: .save), clip, erase, PaintCommand(kind: .restore)]
        let content = PaintContentStore.Content(
            commands: commands, payload: bytes, width: 1024, height: 8)
        let damage = RenderRect(x: 239, y: -1, w: 10, h: 10)
        let selected = content.commands(intersecting: damage)
        #expect(selected.count == 7)
        let full = render(width: 1024, height: 8, commands: commands, payload: bytes)
        let partial = render(width: 1024, height: 8, commands: selected, payload: bytes)
        for y in 0..<8 {
            for x in 240..<248 {
                #expect(pixel(full, x, y, width: 1024) == pixel(partial, x, y, width: 1024))
            }
        }
        #expect(pixel(partial, 240, 4, width: 1024).3 == 0)
        #expect(pixel(partial, 247, 4, width: 1024).3 == 255)
        commands[0].blurSigma = 1
        let filtered = PaintContentStore.Content(
            commands: commands, payload: bytes, width: 1024, height: 8)
        #expect(filtered.commands(intersecting: damage) == commands)
    }

    @Test func imageCommandDrawsResolvedPixels() {
        let command = PaintCommand(
            kind: .image, x: 0, y: 0, w: 20, h: 20,
            imageHandle: 7, antialias: false)

        let pixels = render(
            width: 20, height: 20, commands: [command], payload: [],
            resources: .redImage(handle: 7))

        #expect(!pixels.isEmpty)
        let center = pixel(pixels, 10, 10, width: 20)
        #expect(center.0 > 200 && center.1 == 0 && center.2 == 0)
    }

    @Test func aFilledPathPaintsWhereItWasAuthored() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(10, 10, 20, 20)
        let command = pathCommand(verbs: verbs, points: points, into: &payload)

        let pixels = render(width: 40, height: 40, commands: [command], payload: payload)
        #expect(!pixels.isEmpty)
        #expect(pixel(pixels, 20, 20, width: 40).0 > 200, "inside is painted")
        #expect(pixel(pixels, 2, 2, width: 40).0 == 0, "outside is not")
    }

    /// Points are authored in layer-local units and scaled into raster space.
    /// A geometry that lands correctly at 1x but not at 2x means the scale is
    /// being applied to the wrong floats.
    @Test func geometryScalesIntoRasterSpace() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(5, 5, 10, 10)
        let command = pathCommand(verbs: verbs, points: points, into: &payload)

        let pixels = render(
            width: 40, height: 40, commands: [command], payload: payload,
            scaleX: 2, scaleY: 2)
        #expect(!pixels.isEmpty)
        // Authored 5..15 → raster 10..30.
        #expect(pixel(pixels, 20, 20, width: 40).0 > 200, "scaled interior is painted")
        #expect(pixel(pixels, 12, 12, width: 40).0 > 200, "scaled near-corner is painted")
        #expect(pixel(pixels, 6, 6, width: 40).0 == 0, "unscaled position is not painted")
    }

    /// An arc verb packs (origin, size, startAngle, sweepAngle). The first four
    /// floats scale; the two angles must not. Scaling the angles would rotate
    /// and resize the sweep — which reads as "the ring is wrong" rather than as
    /// a failure.
    @Test func arcAnglesAreNotScaledWithGeometry() {
        // A full circle: sweeping 360° is scale-invariant in *shape*, so if the
        // angles were scaled the sweep would no longer close the circle.
        var payload: [UInt8] = []
        // move (2 floats) + arc (6: oval origin, oval size, start, sweep).
        let command = pathCommand(
            verbs: [.move, .arc],
            points: [10, 10, /* oval */ 10, 10, 20, 20, /* angles */ 0, 360],
            into: &payload)

        let pixels = render(
            width: 80, height: 80, commands: [command], payload: payload,
            scaleX: 2, scaleY: 2)
        #expect(!pixels.isEmpty)
        // Authored oval 10..30 → raster 20..60; its centre is painted.
        #expect(pixel(pixels, 40, 40, width: 80).0 > 200, "the full circle is filled")
        #expect(pixel(pixels, 4, 4, width: 80).0 == 0, "nothing outside the oval")
    }

    /// Regression: Skia's `arcTo` emits nothing at a full sweep, so a
    /// 360-degree arc silently disappeared. That is not an edge case — it is
    /// `Path.addEllipse` (every dot indicator) and a progress ring at 100%.
    /// The facade now converts a full sweep to an oval.
    @Test func aFullSweepArcRendersRatherThanVanishing() {
        for sweep in [Float(360), -360, 540] {
            var payload: [UInt8] = []
            let command = pathCommand(
                verbs: [.arc], points: [10, 10, 20, 20, 0, sweep], into: &payload)
            let pixels = render(
                width: 40, height: 40, commands: [command], payload: payload)
            #expect(!pixels.isEmpty)
            #expect(
                pixel(pixels, 20, 20, width: 40).0 > 200,
                "a \(sweep)-degree sweep must render")
        }
    }

    /// A partial sweep still goes through `arcTo` and must not be filled like a
    /// closed shape.
    @Test func aPartialSweepArcIsNotAFullOval() {
        var payload: [UInt8] = []
        let command = pathCommand(
            verbs: [.arc], points: [10, 10, 20, 20, 0, 180],
            into: &payload, stroke: true, strokeWidth: 2)
        let pixels = render(width: 40, height: 40, commands: [command], payload: payload)
        #expect(!pixels.isEmpty)
        #expect(pixel(pixels, 20, 14, width: 40).0 == 0, "the unswept half stays clear")
    }

    @Test func aStrokedPathLeavesItsInteriorUnpainted() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(10, 10, 20, 20)
        let command = pathCommand(
            verbs: verbs, points: points, into: &payload,
            stroke: true, strokeWidth: 2)

        let pixels = render(width: 40, height: 40, commands: [command], payload: payload)
        #expect(!pixels.isEmpty)
        #expect(pixel(pixels, 20, 10, width: 40).0 > 200, "the edge is stroked")
        #expect(pixel(pixels, 20, 20, width: 40).0 == 0, "the interior stays clear")
    }

    @Test func aCommandTransformAndBackingScaleApplyExactlyOnce() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 10, 10)
        let command = pathCommand(
            verbs: verbs, points: points, into: &payload,
            transform: PaintTransform(
                a: 2, b: 0, c: 0, d: 1, tx: 5, ty: 3))

        let pixels = render(
            width: 64, height: 32, commands: [command], payload: payload,
            scaleX: 2, scaleY: 2)
        // local 0...10 -> command x 5...25 -> backing x 10...50.
        #expect(pixel(pixels, 12, 8, width: 64).0 > 200)
        #expect(pixel(pixels, 48, 20, width: 64).0 > 200)
        #expect(pixel(pixels, 6, 8, width: 64).0 == 0)
        #expect(pixel(pixels, 54, 8, width: 64).0 == 0)
    }

    @Test func anisotropicScaleTransformsAStrokeAsAnOutline() {
        var payload: [UInt8] = []
        let command = pathCommand(
            verbs: [.move, .line],
            points: [10, 5, 10, 25],
            into: &payload,
            stroke: true, strokeWidth: 4,
            transform: PaintTransform(
                a: 3, b: 0, c: 0, d: 1, tx: 0, ty: 0))

        let pixels = render(width: 64, height: 32, commands: [command], payload: payload)
        #expect(pixel(pixels, 25, 15, width: 64).0 > 200, "x scale widens the outline")
        #expect(pixel(pixels, 22, 15, width: 64).0 == 0, "outline has a finite edge")
        #expect(pixel(pixels, 30, 3, width: 64).0 == 0, "y width is not also tripled")
    }

    @Test func reflectionMapsGeometryWithoutStandardizingItAway() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(5, 5, 10, 10)
        let command = pathCommand(
            verbs: verbs, points: points, into: &payload,
            transform: PaintTransform(
                a: -1, b: 0, c: 0, d: 1, tx: 30, ty: 0))

        let pixels = render(width: 40, height: 24, commands: [command], payload: payload)
        #expect(pixel(pixels, 16, 10, width: 40).0 > 200)
        #expect(pixel(pixels, 24, 10, width: 40).0 > 200)
        #expect(pixel(pixels, 8, 10, width: 40).0 == 0)
    }

    @Test func aCollapsedTransformProducesNoVisibleStroke() {
        var payload: [UInt8] = []
        let command = pathCommand(
            verbs: [.move, .line],
            points: [5, 5, 25, 25],
            into: &payload,
            stroke: true, strokeWidth: 10,
            transform: PaintTransform(
                a: 0, b: 0, c: 0, d: 0, tx: 20, ty: 20))

        let pixels = render(width: 40, height: 40, commands: [command], payload: payload)
        #expect(!pixels.isEmpty)
        for y in 0..<40 {
            for x in 0..<40 {
                #expect(pixel(pixels, x, y, width: 40).0 == 0)
            }
        }
    }

    // MARK: - Shading

    /// Gradient parameters are split across payload regions: geometry and stops
    /// in the scalar region, colors in the color region. If the decoder read
    /// the stop offset wrong, the ramp would run the wrong way or not at all.
    @Test func aLinearGradientRampsAlongItsAuthoredAxis() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 40, 40)
        let command = pathCommand(
            verbs: verbs, points: points, into: &payload,
            shading: .linearGradient,
            scalars: [0, 0, 40, 0, 0, 1],  // from (0,0) to (40,0), stops at 0 and 1
            colors: [Color(r: 0, g: 0, b: 0, a: 1), Color(r: 1, g: 1, b: 1, a: 1)])

        let pixels = render(width: 40, height: 40, commands: [command], payload: payload)
        #expect(!pixels.isEmpty)
        let left = pixel(pixels, 1, 20, width: 40).0
        let right = pixel(pixels, 38, 20, width: 40).0
        #expect(right > left, "the ramp runs along the authored axis")
        #expect(right > 200 && left < 60, "the ramp spans its full range")
    }

    /// Gradient geometry lives in the same authored space as the path, so it
    /// has to scale with it. A gradient that did not scale would compress into
    /// a corner of a scaled shape.
    @Test func gradientGeometryScalesWithTheGeometry() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 20, 20)
        let command = pathCommand(
            verbs: verbs, points: points, into: &payload,
            shading: .linearGradient,
            scalars: [0, 0, 20, 0, 0, 1],
            colors: [Color(r: 0, g: 0, b: 0, a: 1), Color(r: 1, g: 1, b: 1, a: 1)])

        let pixels = render(
            width: 40, height: 40, commands: [command], payload: payload,
            scaleX: 2, scaleY: 2)
        #expect(!pixels.isEmpty)
        // The ramp must still span the full scaled width, not stop halfway.
        #expect(pixel(pixels, 38, 20, width: 40).0 > 200, "the ramp reaches the far edge")
    }

    @Test func radialGradientBecomesAnEllipseUnderAnisotropicTransform() {
        var payload: [UInt8] = []
        let command = pathCommand(
            verbs: [.move, .arc, .close],
            points: [20, 10, 0, 0, 20, 20, 0, 360],
            into: &payload,
            shading: .radialGradient,
            scalars: [10, 10, 10, 0, 1],
            colors: [
                Color(r: 1, g: 1, b: 1, a: 1),
                Color(r: 0, g: 0, b: 0, a: 1),
            ],
            transform: PaintTransform(
                a: 2, b: 0, c: 0, d: 1, tx: 0, ty: 0))

        let pixels = render(width: 40, height: 20, commands: [command], payload: payload)
        #expect(pixel(pixels, 20, 10, width: 40).0 > 220, "center stays bright")
        #expect(pixel(pixels, 36, 10, width: 40).0 < 80, "x radius becomes 20")
        #expect(pixel(pixels, 20, 18, width: 40).0 < 80, "y radius remains 10")
    }

    @Test func invalidShaderDoesNotDrawFallbackPaint() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 20, 20)
        let command = pathCommand(
            verbs: verbs, points: points, into: &payload,
            shading: .effect, effectHandle: 7)
        for source in ["invalid", "uniform float v; half4 main(float2 p) { return half4(v); }"] {
            let pixels = render(
                width: 20, height: 20, commands: [command], payload: payload,
                resources: .runtimeEffect(handle: 7, source: source))
            let p = pixel(pixels, 10, 10, width: 20)
            #expect(p.0 == 0 && p.1 == 0 && p.2 == 0)
        }
    }

    @Test func aRuntimeEffectShadesThePath() {
        let source = "half4 main(float2 p) { return half4(1, 0, 0, 1); }"

        var payload: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 20, 20)
        let command = pathCommand(
            verbs: verbs, points: points, into: &payload,
            shading: .effect, effectHandle: 7)

        let pixels = render(
            width: 20, height: 20, commands: [command], payload: payload,
            resources: .runtimeEffect(handle: 7, source: source))
        #expect(!pixels.isEmpty)
        let p = pixel(pixels, 10, 10, width: 20)
        #expect(p.0 > 200 && p.1 < 50, "the effect painted red")
    }

    // MARK: - Clip and state

    @Test func clipPathConstrainsLaterCommands() throws {
        var payload: [UInt8] = []
        let (clipVerbs, clipPoints) = rectPath(0, 0, 20, 40)
        let clipSlice = try #require(
            PaintPayload.append(
                to: &payload, verbs: clipVerbs, points: clipPoints))
        let clip = PaintCommand(
            kind: .clipPath, x: 0, y: 0, w: 0, h: 0,
            payloadOffset: clipSlice.offset, payloadLength: clipSlice.length,
            antialias: false)

        let (fillVerbs, fillPoints) = rectPath(0, 0, 40, 40)
        let fill = pathCommand(verbs: fillVerbs, points: fillPoints, into: &payload)

        let pixels = render(
            width: 40, height: 40, commands: [clip, fill], payload: payload)
        #expect(!pixels.isEmpty)
        #expect(pixel(pixels, 10, 20, width: 40).0 > 200, "inside the clip paints")
        #expect(pixel(pixels, 30, 20, width: 40).0 == 0, "outside the clip does not")
    }

    @Test func aTransformedClipPersistsForLaterCommands() throws {
        var payload: [UInt8] = []
        let (clipVerbs, clipPoints) = rectPath(0, 0, 10, 40)
        let clipSlice = try #require(
            PaintPayload.append(
                to: &payload, verbs: clipVerbs, points: clipPoints))
        let clip = PaintCommand(
            kind: .clipPath, x: 0, y: 0, w: 0, h: 0,
            payloadOffset: clipSlice.offset, payloadLength: clipSlice.length,
            antialias: false,
            transform: PaintTransform(
                a: 1, b: 0, c: 0, d: 1, tx: 10, ty: 0))

        let (fillVerbs, fillPoints) = rectPath(0, 0, 40, 40)
        let fill = pathCommand(verbs: fillVerbs, points: fillPoints, into: &payload)
        let pixels = render(
            width: 40, height: 40, commands: [clip, fill], payload: payload)
        #expect(pixel(pixels, 15, 20, width: 40).0 > 200)
        #expect(pixel(pixels, 5, 20, width: 40).0 == 0)
        #expect(pixel(pixels, 25, 20, width: 40).0 == 0)
    }

    @Test func anEmptyPathProducesAnEmptyClip() throws {
        var payload: [UInt8] = []
        let clipSlice = try #require(
            PaintPayload.append(to: &payload))
        let clip = PaintCommand(
            kind: .clipPath, x: 0, y: 0, w: 0, h: 0,
            payloadOffset: clipSlice.offset, payloadLength: clipSlice.length,
            antialias: false,
            transform: PaintTransform(
                a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0))
        let (fillVerbs, fillPoints) = rectPath(0, 0, 40, 40)
        let fill = pathCommand(verbs: fillVerbs, points: fillPoints, into: &payload)

        let pixels = render(
            width: 40, height: 40, commands: [clip, fill], payload: payload)
        #expect(pixel(pixels, 20, 20, width: 40).0 == 0)
    }

    /// `save`/`restore` scope a clip. Without the restore the second fill would
    /// still be clipped — which is what an unbalanced stack looks like.
    @Test func restoreUndoesAClip() throws {
        var payload: [UInt8] = []
        let save = PaintCommand(kind: .save, x: 0, y: 0, w: 0, h: 0)

        let (clipVerbs, clipPoints) = rectPath(0, 0, 20, 40)
        let clipSlice = try #require(
            PaintPayload.append(
                to: &payload, verbs: clipVerbs, points: clipPoints))
        let clip = PaintCommand(
            kind: .clipPath, x: 0, y: 0, w: 0, h: 0,
            payloadOffset: clipSlice.offset, payloadLength: clipSlice.length,
            antialias: false)

        let restore = PaintCommand(kind: .restore, x: 0, y: 0, w: 0, h: 0)
        let (fillVerbs, fillPoints) = rectPath(0, 0, 40, 40)
        let fill = pathCommand(verbs: fillVerbs, points: fillPoints, into: &payload)

        let pixels = render(
            width: 40, height: 40,
            commands: [save, clip, restore, fill], payload: payload)
        #expect(!pixels.isEmpty)
        #expect(
            pixel(pixels, 30, 20, width: 40).0 > 200,
            "after restore the clip no longer applies")
    }

    /// One canvas takes one list of commands after another. Whatever a list
    /// saves, restores or clips too often, the next finds the canvas as the
    /// first did, and the canvas's own clip stays.
    @Test func commandsLeaveTheCanvasAsTheyFoundIt() throws {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 4, 8)
        let slice = try #require(PaintPayload.append(to: &payload, verbs: verbs, points: points))
        let clip = PaintCommand(
            kind: .clipPath, x: 0, y: 0, w: 0, h: 0, payloadOffset: slice.offset,
            payloadLength: slice.length, antialias: false)
        let save = PaintCommand(kind: .save, x: 0, y: 0, w: 0, h: 0)
        let restore = PaintCommand(kind: .restore, x: 0, y: 0, w: 0, h: 0)
        let fill = PaintCommand(
            kind: .rect, x: 0, y: 0, w: 8, h: 8, color: Color(r: 1, g: 1, b: 1, a: 1))

        for unbalanced in [[clip], [save, clip], [save, save, clip], [restore, restore, clip]] {
            let surface = unsafe bitmeadow.skia.makeRasterSurface(8, 8)
            let canvas = unsafe surface.getCanvas()
            var black = bitmeadow.skia.Color()
            black.a = 1
            unsafe canvas.clear(black)
            unsafe canvas.save()
            unsafe canvas.clipRect(bitmeadow.skia.RectF(x: 0, y: 0, width: 6, height: 8), false)
            for commands in [unbalanced, [fill]] {
                unsafe PaintRasterizer.draw(
                    commands: commands, payload: payload, onto: canvas, scaleX: 1, scaleY: 1,
                    resolveImage: { _ in nil }, resolveEffect: { _ in nil })
            }
            var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
            var span = pixels.mutableSpan
            let isRead = unsafe surface.readPixelsRGBA(&span, 8 * 4)
            #expect(isRead)
            let shown = (0..<8).map { pixel(pixels, $0, 4, width: 8).0 }
            #expect(shown == [255, 255, 255, 255, 255, 255, 0, 0], "after \(unbalanced.count)")
        }
    }

    // MARK: - Malformed input

    /// A payload slice that does not decode must drop that draw, not paint
    /// arbitrary geometry from misread bytes. The surrounding commands still
    /// draw.
    @Test func anUndecodableCommandIsDroppedWithoutAffectingOthers() {
        var payload: [UInt8] = []
        let (verbs, points) = rectPath(0, 0, 40, 40)
        let good = pathCommand(verbs: verbs, points: points, into: &payload)

        // Length past the end of the blob.
        let bad = PaintCommand(
            kind: .path, x: 0, y: 0, w: 0, h: 0,
            payloadOffset: 0, payloadLength: UInt32(payload.count + 64))

        let pixels = render(
            width: 40, height: 40, commands: [bad, good], payload: payload)
        #expect(!pixels.isEmpty)
        #expect(pixel(pixels, 20, 20, width: 40).0 > 200, "the valid command still drew")
    }

    @Test func aCommandWhoseVerbsOverConsumePointsIsDropped() {
        var payload: [UInt8] = []
        let command = pathCommand(verbs: [.move, .close], points: [0, 0], into: &payload)
        // Corrupt the second verb so it consumes two more floats than supplied.
        payload[PaintPayload.headerByteCount + 1] = PaintPathVerb.line.rawValue

        let pixels = render(width: 20, height: 20, commands: [command], payload: payload)
        #expect(!pixels.isEmpty)
        #expect(pixel(pixels, 10, 10, width: 20).0 == 0, "nothing was drawn")
    }
}

/// Stroke caps and joins.
///
/// These were settable state on `GraphicsContext` that nothing recorded, so every
/// stroke painted butt-capped and miter-joined whatever the caller asked for.
/// Pixels are the only honest test: a cap is a few pixels past the end of a
/// line, and nothing short of drawing shows whether they are there.
@Suite struct StrokeCapJoinTests {
    private func render(
        _ commands: [PaintCommand], payload: [UInt8], size: Int32 = 40
    ) -> [UInt8] {
        renderPaintFixture(
            width: size, height: size, commands: commands, payload: payload)
    }

    private func red(_ pixels: [UInt8], _ x: Int, _ y: Int, size: Int = 40) -> UInt8 {
        pixels[(y * size + x) * 4]
    }

    /// A horizontal line from x=10 to x=30 at y=20, stroked 8 wide.
    private func line(
        into payload: inout [UInt8],
        cap: PaintStrokeCap = .butt,
        join: PaintStrokeJoin = .miter
    ) -> PaintCommand {
        guard
            let slice = PaintPayload.append(
                to: &payload, verbs: [.move, .line], points: [10, 20, 30, 20],
                scalars: [], colors: [])
        else { preconditionFailure("Invalid paint fixture") }
        return PaintCommand(
            kind: .path, x: 0, y: 0, w: 0, h: 0,
            strokeWidth: 8, color: Color(r: 1, g: 1, b: 1, a: 1),
            payloadOffset: slice.offset, payloadLength: slice.length,
            stroke: true, antialias: false,
            strokeCap: cap, strokeJoin: join)
    }

    /// The default: the stroke stops dead at the endpoint.
    @Test func aButtCapEndsAtTheEndpoint() {
        var payload: [UInt8] = []
        let pixels = render([line(into: &payload)], payload: payload)
        #expect(!pixels.isEmpty)
        #expect(red(pixels, 20, 20) > 200, "the line is drawn")
        #expect(red(pixels, 32, 20) == 0, "nothing past the endpoint")
    }

    /// A square cap extends by half the stroke width — 4px here, so x=32 is
    /// inside it and x=36 is not.
    @Test func aSquareCapExtendsPastTheEndpoint() {
        var payload: [UInt8] = []
        let pixels = render([line(into: &payload, cap: .square)], payload: payload)
        #expect(red(pixels, 32, 20) > 200, "the cap covers past the endpoint")
        #expect(red(pixels, 36, 20) == 0, "but only by half the stroke width")
    }

    /// A round cap also extends, but curves — so it covers the centre line past
    /// the endpoint while leaving the corner of that extension empty.
    @Test func aRoundCapIsRoundedRatherThanSquare() {
        var payload: [UInt8] = []
        let pixels = render([line(into: &payload, cap: .round)], payload: payload)
        #expect(red(pixels, 32, 20) > 200, "covered along the centre")
        #expect(red(pixels, 33, 17) == 0, "the corner a square cap would fill is empty")
    }

    /// The corner treatment of a bent stroke. A mitered corner comes to a point
    /// past the join; a bevelled one is cut off, so the outermost corner pixel
    /// distinguishes them.
    @Test func joinsDifferAtACorner() {
        func corner(_ join: PaintStrokeJoin) -> [UInt8] {
            var payload: [UInt8] = []
            guard
                let slice = PaintPayload.append(
                    to: &payload, verbs: [.move, .line, .line],
                    points: [10, 30, 20, 10, 30, 30], scalars: [], colors: [])
            else { preconditionFailure("Invalid paint fixture") }
            let command = PaintCommand(
                kind: .path, x: 0, y: 0, w: 0, h: 0,
                strokeWidth: 8, color: Color(r: 1, g: 1, b: 1, a: 1),
                payloadOffset: slice.offset, payloadLength: slice.length,
                stroke: true, antialias: false,
                strokeCap: .butt, strokeJoin: join)
            return render([command], payload: payload)
        }

        let mitered = corner(.miter)
        let bevelled = corner(.bevel)
        #expect(!mitered.isEmpty && !bevelled.isEmpty)
        // The apex sits above the join; a miter fills it and a bevel does not.
        #expect(red(mitered, 20, 6) > 200, "the miter comes to a point")
        #expect(red(bevelled, 20, 6) == 0, "the bevel is cut off")
    }
}

/// Rotated draws.
///
/// A command whose transform rotates or skews states geometry in its own space
/// and carries the matrix. Before that, the recorder folded the transform into
/// the geometry by taking an axis-aligned bounding box — so a rotated image,
/// glyph run, or background box drew upright at the wrong size, and nothing
/// indicated the rotation had been dropped.
@Suite struct RotatedDrawTests {
    private func render(_ commands: [PaintCommand], size: Int32 = 40) -> [UInt8] {
        renderPaintFixture(
            width: size, height: size, commands: commands, payload: [])
    }

    private func red(_ pixels: [UInt8], _ x: Int, _ y: Int, size: Int = 40) -> UInt8 {
        pixels[(y * size + x) * 4]
    }

    /// A 45°-rotated square about the canvas centre. Its corners land on the
    /// axes and its edges pull away from the diagonals — a diamond. An
    /// axis-aligned box cannot produce that, which is what makes this decisive.
    private func rotatedSquare() -> PaintCommand {
        let angle = Double.pi / 4
        let (c, s) = (Float(cos(angle)), Float(sin(angle)))
        // Rotate about (20, 20): translate out, rotate, translate back.
        return PaintCommand(
            kind: .rect, x: -10, y: -10, w: 20, h: 20,
            color: Color(r: 1, g: 1, b: 1, a: 1), antialias: false,
            transform: PaintTransform(
                a: c, b: s, c: -s, d: c, tx: 20, ty: 20))
    }

    @Test func aRotatedRectDrawsRotated() {
        let pixels = render([rotatedSquare()])
        #expect(!pixels.isEmpty)
        #expect(red(pixels, 20, 20) > 200, "the centre is covered either way")
        // A 20x20 square rotated 45° has a half-diagonal of ~14, so it reaches
        // further along the axes than its unrotated half-width of 10.
        #expect(red(pixels, 20, 8) > 200, "the corner reaches up the axis")
        // ...and pulls in along the diagonals, where an upright square would be
        // solid.
        #expect(red(pixels, 12, 12) == 0, "the diagonal is outside the diamond")
    }

    /// The same geometry with no transform: an upright square, inverted at
    /// exactly the two probe points above. This is the picture the old encoder
    /// produced for a rotated draw.
    @Test func anUnrotatedRectIsTheOppositePicture() {
        let command = PaintCommand(
            kind: .rect, x: 10, y: 10, w: 20, h: 20,
            color: Color(r: 1, g: 1, b: 1, a: 1), antialias: false)
        let pixels = render([command])
        #expect(red(pixels, 20, 8) == 0, "an upright square does not reach here")
        #expect(red(pixels, 12, 12) > 200, "and is solid on the diagonal")
    }

    /// The transform must not leak into whatever is drawn next — it is scoped to
    /// its own command.
    @Test func aCarriedTransformDoesNotLeak() {
        let after = PaintCommand(
            kind: .rect, x: 0, y: 0, w: 6, h: 6,
            color: Color(r: 1, g: 1, b: 1, a: 1), antialias: false)
        let pixels = render([rotatedSquare(), after])
        #expect(red(pixels, 2, 2) > 200, "the second command drew at the origin")
    }

    /// Device scale composes with the carried matrix rather than replacing it.
    @Test func deviceScaleStillApplies() {
        // An unrotated-but-carried transform: identity linear part, translation
        // only, so the effect of the device scale is readable on its own.
        let command = PaintCommand(
            kind: .rect, x: 0, y: 0, w: 5, h: 5,
            color: Color(r: 1, g: 1, b: 1, a: 1), antialias: false,
            transform: PaintTransform(a: 1, b: 0.0001, c: 0, d: 1, tx: 0, ty: 0))
        let pixels = renderPaintFixture(
            width: 40, height: 40, commands: [command], payload: [],
            scaleX: 2, scaleY: 2)
        #expect(red(pixels, 8, 8) > 200, "a 5px square at 2x covers 10px")
        #expect(red(pixels, 12, 12) == 0, "and no further")
    }
}
