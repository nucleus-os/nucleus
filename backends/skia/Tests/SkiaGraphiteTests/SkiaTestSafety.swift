import SkiaGraphiteBridge

/// Test-only safe view over pixels a caller writes in place. The bytes are
/// lent only inside `withBytes`, while the wrapper keeps the pixels unfinished.
@safe struct RasterFixturePixels {
    private var pixels: bitmeadow.skia.RasterPixels

    init(width: Int32, height: Int32) {
        pixels = bitmeadow.skia.makeRasterPixelsRGBA(width, height)
    }

    var isValid: Bool { pixels.isValid() }

    mutating func withBytes<Result>(_ body: (inout MutableSpan<UInt8>) -> Result) -> Result {
        let memory = unsafe pixels.bytes()
        let bytes = unsafe UnsafeMutableBufferPointer(
            start: memory.__dataUnsafe(), count: Int(memory.size()))
        var span = unsafe bytes.mutableSpan
        return body(&span)
    }

    mutating func finish() -> RasterFixtureImage {
        RasterFixtureImage(pixels.finish())
    }
}

/// Test-only safe view over an immutable C++ raster image. The wrapper never
/// exposes the RAII value, and readback validates the live byte span it lends.
@safe struct RasterFixtureImage {
    private let image: bitmeadow.skia.RasterImage

    init(_ image: bitmeadow.skia.RasterImage) {
        self.image = image
    }

    var isValid: Bool { image.isValid() }
    var width: Int32 { image.width() }
    var height: Int32 { image.height() }

    func readPixelsRGBA(into bytes: inout [UInt8], rowBytes: Int32) -> Bool {
        var span = bytes.mutableSpan
        return image.readPixelsRGBA(&span, rowBytes)
    }

    var isExtendedRange: Bool { image.isExtendedRange() }

    /// One pixel as unpremultiplied extended sRGB.
    func extendedPixel(x: Int, y: Int) -> (Float, Float, Float, Float) {
        let pixelWidth = Int(width)
        var floats = [Float](repeating: 0, count: pixelWidth * Int(height) * 4)
        var span = floats.mutableSpan
        precondition(image.readPixelsExtendedSRGB(&span, Int32(pixelWidth * 4)))
        let index = (y * pixelWidth + x) * 4
        return (floats[index], floats[index + 1], floats[index + 2], floats[index + 3])
    }

    func pixel(x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        let pixelWidth = Int(width)
        var bytes = [UInt8](
            repeating: 0,
            count: pixelWidth * Int(height) * 4)
        precondition(
            readPixelsRGBA(
                into: &bytes,
                rowBytes: Int32(pixelWidth * 4)))
        let index = (y * pixelWidth + x) * 4
        return (
            bytes[index],
            bytes[index + 1],
            bytes[index + 2],
            bytes[index + 3]
        )
    }
}

/// Test-only owned path; its C++ value is immutable after construction.
@safe struct RasterFixturePath {
    fileprivate let value: bitmeadow.skia.Path

    init(_ value: bitmeadow.skia.Path) {
        self.value = value
    }

    func isValid() -> Bool { value.isValid() }
}

/// Test-only owned shader; its C++ value is immutable after construction.
@safe struct RasterFixtureShader {
    fileprivate let value: bitmeadow.skia.Shader

    init(_ value: bitmeadow.skia.Shader) {
        unsafe self.value = unsafe value
    }

    func isValid() -> Bool { unsafe value.isValid() }
}

/// Test-only compiled effect whose methods return safe shader wrappers.
@safe struct RasterFixtureEffect {
    private let value: bitmeadow.skia.RuntimeEffect

    init(_ source: String) {
        let sourceBytes = Array(source.utf8)
        value = bitmeadow.skia.makeRuntimeEffect(sourceBytes.span)
    }

    func isValid() -> Bool { value.isValid() }

    func makeShader(_ uniforms: [Float]) -> RasterFixtureShader {
        unsafe RasterFixtureShader(value.makeShader(uniforms.span))
    }
}

/// Canvas access is confined to the synchronous raster-render closure.
@safe struct RasterFixtureCanvas {
    private let value: bitmeadow.skia.Canvas

    init(_ value: bitmeadow.skia.Canvas) {
        unsafe self.value = value
    }

    func drawPath(_ path: RasterFixturePath, _ paint: bitmeadow.skia.Paint) {
        unsafe value.drawPath(path.value, paint)
    }

    func drawPathWithShader(
        _ path: RasterFixturePath,
        _ shader: RasterFixtureShader,
        _ paint: bitmeadow.skia.Paint
    ) {
        unsafe value.drawPathWithShader(path.value, shader.value, paint)
    }

    func drawRRect(
        _ rect: bitmeadow.skia.RectF,
        _ radii: bitmeadow.skia.RRectRadii,
        _ paint: bitmeadow.skia.Paint
    ) {
        unsafe value.drawRRect(rect, radii, paint)
    }

    func clipPath(_ path: RasterFixturePath, _ antialias: Bool) {
        unsafe value.clipPath(path.value, antialias)
    }

    func concat(_ matrix: [Float]) {
        precondition(matrix.count == 9)
        unsafe value.concat(matrix.span)
    }
}

func makeRasterFixturePath(
    _ verbs: [UInt8],
    _ points: [Float],
    evenOdd: Bool = false
) -> RasterFixturePath {
    RasterFixturePath(
        bitmeadow.skia.makePath(verbs.span, points.span, evenOdd))
}

func makeLinearGradientFixture(
    colors: [bitmeadow.skia.Color],
    x0: Float,
    y0: Float,
    x1: Float,
    y1: Float
) -> RasterFixtureShader {
    unsafe RasterFixtureShader(
        bitmeadow.skia.makeLinearGradient(
            x0, y0, x1, y1, colors.span, [Float]().span, .clamp))
}

func makeSweepGradientFixture(
    colors: [bitmeadow.skia.Color],
    centerX: Float,
    centerY: Float,
    start: Float,
    end: Float
) -> RasterFixtureShader {
    unsafe RasterFixtureShader(
        bitmeadow.skia.makeSweepGradient(
            centerX, centerY, start, end,
            colors.span, [Float]().span, .clamp))
}

func renderRasterFixture(
    width: Int32,
    height: Int32,
    _ body: (RasterFixtureCanvas) -> Void
) -> [UInt8] {
    let surface = unsafe bitmeadow.skia.makeRasterSurface(width, height)
    guard unsafe surface.isValid() else { return [] }
    let canvas = unsafe surface.getCanvas()
    var clear = bitmeadow.skia.Color()
    clear.a = 1
    unsafe canvas.clear(clear)
    body(unsafe RasterFixtureCanvas(canvas))

    var pixels = [UInt8](repeating: 0, count: Int(width * height) * 4)
    var pixelSpan = pixels.mutableSpan
    let ok = unsafe surface.readPixelsRGBA(&pixelSpan, Int32(width * 4))
    return ok ? pixels : []
}
