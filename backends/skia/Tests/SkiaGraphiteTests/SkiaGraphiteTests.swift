import SkiaGraphiteBridge
import Testing

// Proves the renderer's Skia link end to end: the bitmeadow::skia Graphite façade
// imports under C++ interop and links against the full GN/Ninja-built Skia
// archive set (Graphite/native Vulkan + codecs + text). A real raster Skia op runs
// (no GPU/Vulkan context needed for the CPU raster path).
@Test func graphiteFacadeLinksAndRunsRasterOp() {
    let px: [UInt8] = [
        255, 0, 0, 255, 0, 255, 0, 255,
        0, 0, 255, 255, 255, 255, 0, 255,
    ]
    let img = RasterFixtureImage(
        bitmeadow.skia.makeRasterImageRGBA(2, 2, px.span))
    #expect(img.isValid)
    #expect(img.width == 2)
    #expect(img.height == 2)
}

/// Pixels written in place are the image's pixels, and once they are, the
/// value that lent them for writing lends nothing: an image cannot change.
@Test func pixelsWrittenInPlaceBecomeTheImage() {
    let written: [UInt8] = [
        255, 0, 0, 255, 0, 255, 0, 255,
        0, 0, 255, 255, 64, 64, 64, 128,
    ]
    var pixels = RasterFixturePixels(width: 2, height: 2)
    #expect(pixels.isValid)
    let arrivedZeroed = pixels.withBytes { bytes in
        guard bytes.count == written.count else { return false }
        var zeroed = true
        for index in written.indices {
            zeroed = zeroed && bytes[index] == 0
            bytes[index] = written[index]
        }
        return zeroed
    }
    #expect(arrivedZeroed, "sixteen bytes, all zero until written")
    let image = pixels.finish()
    #expect(image.isValid)
    #expect(image.width == 2)
    #expect(image.height == 2)
    var read = [UInt8](repeating: 0, count: written.count)
    #expect(image.readPixelsRGBA(into: &read, rowBytes: 8))
    #expect(read == written)

    #expect(!pixels.isValid)
    let remaining = pixels.withBytes { $0.count }
    #expect(remaining == 0)
    let second = pixels.finish()
    #expect(!second.isValid)
}

@Test func pixelsOfAnInvalidSizeAreRefused() {
    for (width, height) in [(0, 4), (4, 0), (-1, 4), (32_769, 1), (32_768, 32_768)] {
        var pixels = RasterFixturePixels(width: Int32(width), height: Int32(height))
        #expect(!pixels.isValid)
        let count = pixels.withBytes { $0.count }
        #expect(count == 0)
        let image = pixels.finish()
        #expect(!image.isValid)
    }
}

@Test func paintInteropEnumsAcceptEveryDeclaredValueAndRejectUnknownValues() {
    var paint = bitmeadow.skia.Paint()

    for raw in Int32(0)...7 {
        #expect(bitmeadow.skia.setPaintBlend(&paint, raw))
        #expect(Int32(paint.blend.rawValue) == raw)
    }
    #expect(!bitmeadow.skia.setPaintBlend(&paint, 8))
    #expect(Int32(paint.blend.rawValue) == 7, "rejection leaves the paint unchanged")

    for raw in Int32(0)...2 {
        #expect(bitmeadow.skia.setPaintStyle(&paint, raw))
        #expect(Int32(paint.style.rawValue) == raw)
        #expect(bitmeadow.skia.setPaintStrokeCap(&paint, raw))
        #expect(Int32(paint.strokeCap.rawValue) == raw)
        #expect(bitmeadow.skia.setPaintStrokeJoin(&paint, raw))
        #expect(Int32(paint.strokeJoin.rawValue) == raw)
    }
    #expect(!bitmeadow.skia.setPaintStyle(&paint, -1))
    #expect(!bitmeadow.skia.setPaintStrokeCap(&paint, 3))
    #expect(!bitmeadow.skia.setPaintStrokeJoin(&paint, 3))
    #expect(Int32(paint.style.rawValue) == 2)
    #expect(Int32(paint.strokeCap.rawValue) == 2)
    #expect(Int32(paint.strokeJoin.rawValue) == 2)
}

// MARK: - Raster harness

/// Draw into a CPU raster surface and read the pixels back. Needs no Graphite
/// context, so the drawing façade is verifiable headless.
private func render(
    width: Int32, height: Int32, _ body: (RasterFixtureCanvas) -> Void
) -> [UInt8] {
    renderRasterFixture(width: width, height: height, body)
}

private func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int, width: Int) -> (
    UInt8, UInt8, UInt8, UInt8
) {
    let i = (y * width + x) * 4
    return (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
}

private func opaqueWhite() -> bitmeadow.skia.Color {
    var c = bitmeadow.skia.Color()
    c.r = 1
    c.g = 1
    c.b = 1
    c.a = 1
    return c
}

private func makePath(
    _ verbs: [UInt8], _ points: [Float], evenOdd: Bool = false
) -> RasterFixturePath {
    makeRasterFixturePath(verbs, points, evenOdd: evenOdd)
}

private let move = UInt8(bitmeadow.skia.PathVerb.move.rawValue)
private let line = UInt8(bitmeadow.skia.PathVerb.line.rawValue)
private let closeVerb = UInt8(bitmeadow.skia.PathVerb.close.rawValue)

// MARK: - Stroke vs fill

/// The defect under test: a paint carrying a `strokeWidth` but no stroke
/// style renders as a solid fill, because Skia defaults to fill. Nothing in the
/// tree rendered a border before, so nothing caught it. A stroked rect path must
/// leave its interior untouched.
@Test func strokedPathLeavesItsInteriorUnpainted() {
    let path = makePath(
        [move, line, line, line, closeVerb],
        [10, 10, 30, 10, 30, 30, 10, 30])

    let pixels = render(width: 40, height: 40) { canvas in
        var paint = bitmeadow.skia.Paint()
        paint.color = opaqueWhite()
        paint.style = .stroke
        paint.strokeWidth = 2
        paint.antialias = false
        canvas.drawPath(path, paint)
    }
    #expect(!pixels.isEmpty, "raster surface readback")

    // On the edge: painted.
    let onEdge = pixel(pixels, 20, 10, width: 40)
    #expect(onEdge.0 > 200, "stroke paints the edge")

    // Interior: untouched. This is what fails when style defaults to fill.
    let interior = pixel(pixels, 20, 20, width: 40)
    #expect(interior.0 == 0, "stroke must not fill the interior")

    // Outside: untouched.
    let outside = pixel(pixels, 2, 2, width: 40)
    #expect(outside.0 == 0, "stroke must not paint outside")
}

@Test func filledPathPaintsItsInterior() {
    let path = makePath(
        [move, line, line, line, closeVerb],
        [10, 10, 30, 10, 30, 30, 10, 30])

    let pixels = render(width: 40, height: 40) { canvas in
        var paint = bitmeadow.skia.Paint()
        paint.color = opaqueWhite()
        paint.style = .fill
        paint.antialias = false
        canvas.drawPath(path, paint)
    }
    #expect(!pixels.isEmpty)
    #expect(pixel(pixels, 20, 20, width: 40).0 > 200, "fill paints the interior")
    #expect(pixel(pixels, 2, 2, width: 40).0 == 0, "fill stays inside")
}

// MARK: - Path encoding

/// A verb array that runs past the supplied points is malformed. It must fail
/// loudly rather than yield a partially-built path that renders wrong geometry.
@Test func makePathRejectsTruncatedPointArray() {
    // Two verbs need four floats; supply two.
    let path = makePath([move, line], [0, 0])
    #expect(!path.isValid(), "truncated point array is rejected")
}

@Test func makePathAcceptsAnArcVerb() {
    let arc = UInt8(bitmeadow.skia.PathVerb.arcTo.rawValue)
    // arcTo consumes six floats: oval origin, oval size, start/sweep angles.
    let path = makePath([move, arc], [50, 10, 10, 10, 80, 80, 0, 270])
    #expect(path.isValid(), "arc verb builds a path")
}

/// An arc is a path verb rather than a `drawArc` facade call, so a countdown
/// ring is a stroked path with a round cap — one primitive, not a bespoke one.
@Test func strokedArcPaintsAnOpenRing() {
    let arc = UInt8(bitmeadow.skia.PathVerb.arcTo.rawValue)
    let path = makePath([move, arc], [50, 10, 10, 10, 40, 40, 0, 180])
    #expect(path.isValid())

    let pixels = render(width: 60, height: 60) { canvas in
        var paint = bitmeadow.skia.Paint()
        paint.color = opaqueWhite()
        paint.style = .stroke
        paint.strokeWidth = 3
        paint.strokeCap = .round
        canvas.drawPath(path, paint)
    }
    #expect(!pixels.isEmpty)
    // Sweeping 0°→180° covers the bottom of the oval; the centre stays clear.
    #expect(pixel(pixels, 30, 30, width: 60).0 == 0, "arc is not filled")
}

// MARK: - Gradients

@Test func linearGradientVariesAlongItsAxis() {
    var black = bitmeadow.skia.Color()
    black.a = 1
    let colors = [black, opaqueWhite()]

    let pixels: [UInt8] = {
        let shader = makeLinearGradientFixture(
            colors: colors, x0: 0, y0: 0, x1: 40, y1: 0)
        guard shader.isValid() else { return [] }
        let path = makePath(
            [move, line, line, line, closeVerb],
            [0, 0, 40, 0, 40, 40, 0, 40])
        return render(width: 40, height: 40) { canvas in
            var paint = bitmeadow.skia.Paint()
            paint.color = opaqueWhite()
            canvas.drawPathWithShader(path, shader, paint)
        }
    }()
    #expect(!pixels.isEmpty, "gradient shader built and drew")

    let left = pixel(pixels, 1, 20, width: 40).0
    let right = pixel(pixels, 38, 20, width: 40).0
    #expect(right > left, "linear gradient ramps along its axis")
}

@Test func gradientRequiresAtLeastTwoColors() {
    let one = [opaqueWhite()]
    let shader = makeLinearGradientFixture(
        colors: one, x0: 0, y0: 0, x1: 10, y1: 0)
    #expect(!shader.isValid(), "a one-color gradient is rejected")
}

/// `SkShaders::SweepGradient` returns null unless startAngle < endAngle; the
/// facade rejects the inverted range rather than returning a shader that
/// silently draws nothing.
@Test func sweepGradientRejectsInvertedAngleRange() {
    var black = bitmeadow.skia.Color()
    black.a = 1
    let colors = [black, opaqueWhite()]
    let shader = makeSweepGradientFixture(
        colors: colors, centerX: 20, centerY: 20, start: 270, end: 90)
    #expect(!shader.isValid())
}

// MARK: - Transform

@Test func concatTranslatesSubsequentDraws() {
    let path = makePath(
        [move, line, line, line, closeVerb],
        [0, 0, 10, 0, 10, 10, 0, 10])

    let pixels = render(width: 40, height: 40) { canvas in
        var paint = bitmeadow.skia.Paint()
        paint.color = opaqueWhite()
        paint.antialias = false
        // Row-major translate by (20, 20).
        let m: [Float] = [1, 0, 20, 0, 1, 20, 0, 0, 1]
        canvas.concat(m)
        canvas.drawPath(path, paint)
    }
    #expect(!pixels.isEmpty)
    #expect(pixel(pixels, 25, 25, width: 40).0 > 200, "draw landed at the translated origin")
    #expect(pixel(pixels, 5, 5, width: 40).0 == 0, "nothing at the untranslated origin")
}

// MARK: - Clip

@Test func clipPathConstrainsSubsequentDraws() {
    let clip = makePath(
        [move, line, line, line, closeVerb],
        [0, 0, 20, 0, 20, 40, 0, 40])
    let fill = makePath(
        [move, line, line, line, closeVerb],
        [0, 0, 40, 0, 40, 40, 0, 40])

    let pixels = render(width: 40, height: 40) { canvas in
        var paint = bitmeadow.skia.Paint()
        paint.color = opaqueWhite()
        paint.antialias = false
        canvas.clipPath(clip, false)
        canvas.drawPath(fill, paint)
    }
    #expect(!pixels.isEmpty)
    #expect(pixel(pixels, 10, 20, width: 40).0 > 200, "inside the clip is painted")
    #expect(pixel(pixels, 30, 20, width: 40).0 == 0, "outside the clip is not")
}

// MARK: - Runtime effects

private let solidRed = """
    half4 main(float2 p) { return half4(1, 0, 0, 1); }
    """

private let uniformColor = """
    uniform float4 tint;
    half4 main(float2 p) { return half4(tint); }
    """

/// Compilation is uniform-independent, so a compiled program is reusable across
/// uniform sets. This split is what lets the effect store cache compilation
/// behind a handle while uniforms ride the per-frame payload blob.
@Test func aCompiledEffectVendsShadersForDifferentUniformSets() {
    let effect = RasterFixtureEffect(uniformColor)
    #expect(effect.isValid(), "program compiles")

    let red: [Float] = [1, 0, 0, 1]
    let blue: [Float] = [0, 0, 1, 1]
    let redShader = effect.makeShader(red)
    let blueShader = effect.makeShader(blue)
    #expect(redShader.isValid(), "first uniform set binds")
    #expect(blueShader.isValid(), "second uniform set binds against the same program")
}

@Test func compilingInvalidSkslFails() {
    let effect = RasterFixtureEffect("this is not sksl")
    #expect(!effect.isValid())
}

/// A uniform buffer whose size does not match the program's declared uniforms
/// must fail rather than bind garbage.
@Test func mismatchedUniformSizeIsRejected() {
    let effect = RasterFixtureEffect(uniformColor)
    #expect(effect.isValid())
    let tooFew: [Float] = [1, 0]
    let shader = effect.makeShader(tooFew)
    #expect(!shader.isValid(), "short uniform buffer is rejected")
}

@Test func aRuntimeEffectShaderPaintsThroughDrawPathWithShader() {
    let effect = RasterFixtureEffect(solidRed)
    #expect(effect.isValid())
    let shader = effect.makeShader([])
    #expect(shader.isValid(), "a program with no uniforms binds an empty set")

    let path = makePath(
        [move, line, line, line, closeVerb],
        [0, 0, 20, 0, 20, 20, 0, 20])
    let pixels = render(width: 20, height: 20) { canvas in
        var paint = bitmeadow.skia.Paint()
        paint.color = opaqueWhite()
        paint.antialias = false
        canvas.drawPathWithShader(path, shader, paint)
    }
    #expect(!pixels.isEmpty)
    let p = pixel(pixels, 10, 10, width: 20)
    #expect(p.0 > 200 && p.1 < 50 && p.2 < 50, "the effect painted red")
}

// MARK: - Stroked rounded rect

/// `ViewStyle` emits a border as a **rounded-rect** command carrying the stroke
/// flag, not as a path, so the stroke has to work on that draw call too. Path
/// coverage alone would miss a border that filled when
/// `drawRRect` ignored the style.
@Test func aStrokedRoundedRectLeavesItsInteriorUnpainted() {
    let pixels = render(width: 40, height: 40) { canvas in
        var paint = bitmeadow.skia.Paint()
        paint.color = opaqueWhite()
        paint.style = .stroke
        paint.strokeWidth = 2
        paint.antialias = false
        var rect = bitmeadow.skia.RectF()
        rect.x = 10
        rect.y = 10
        rect.width = 20
        rect.height = 20
        let radii = bitmeadow.skia.RRectRadii(
            topLeft: 4, topRight: 4, bottomRight: 4, bottomLeft: 4)
        canvas.drawRRect(rect, radii, paint)
    }
    #expect(!pixels.isEmpty)
    #expect(pixel(pixels, 20, 10, width: 40).0 > 200, "the border edge paints")
    #expect(pixel(pixels, 20, 20, width: 40).0 == 0, "the interior stays unpainted")
    #expect(pixel(pixels, 2, 2, width: 40).0 == 0, "nothing paints outside")
}

/// The regression this guards: a fill-styled paint carrying a stroke width
/// paints the whole shape. That is exactly what borders did before this work.
@Test func aFilledRoundedRectPaintsItsInteriorEvenWithAStrokeWidth() {
    let pixels = render(width: 40, height: 40) { canvas in
        var paint = bitmeadow.skia.Paint()
        paint.color = opaqueWhite()
        paint.strokeWidth = 2  // set, but style stays .fill
        paint.antialias = false
        var rect = bitmeadow.skia.RectF()
        rect.x = 10
        rect.y = 10
        rect.width = 20
        rect.height = 20
        let radii = bitmeadow.skia.RRectRadii(
            topLeft: 4, topRight: 4, bottomRight: 4, bottomLeft: 4)
        canvas.drawRRect(rect, radii, paint)
    }
    #expect(!pixels.isEmpty)
    #expect(
        pixel(pixels, 20, 20, width: 40).0 > 200,
        "a stroke width alone does not stroke — the style is what matters")
}
@Test func swiftCxxImporterPreservesGraphiteValueABI() {
    #expect(MemoryLayout<bitmeadow.skia.Status>.size == 4)
    #expect(MemoryLayout<bitmeadow.skia.Color>.size == 16)
    #expect(MemoryLayout<bitmeadow.skia.RectF>.size == 16)
    #expect(MemoryLayout<bitmeadow.skia.RRectRadii>.size == 16)
}
