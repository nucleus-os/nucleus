#if os(Windows)
import SkiaGraphiteBridge
import Testing
import WinSDK

/// Graphite through Dawn on D3D12, on WARP: every Windows installation has
/// it, a hosted runner included. A scene of the drawing a frame makes
/// (solid shapes, a path, an uploaded image and text) reads back through
/// Graphite and matches Skia's CPU rasterizer drawing the same scene.
/// Owns its device, context and recorder for one test; none escapes it.
@safe @Suite(.serialized) struct DawnGraphiteTests {
    let device: nucleus.skia.DawnDevice
    let context: nucleus.skia.GraphiteContext
    let recorder: nucleus.skia.Recorder

    init() throws {
        unsafe device = nucleus.skia.makeDawnDevice(.software)
        try #require(unsafe device.isValid(), "Dawn found no WARP adapter")
        try #require(unsafe device.d3d12Device() != nil)
        unsafe context = nucleus.skia.makeGraphiteDawnContext(device)
        try #require(unsafe context.isValid(), "Graphite rejected the Dawn device")
        unsafe recorder = context.makeRecorder()
        try #require(unsafe recorder.isValid())
    }

    @Test func shapesMatchTheCPURasterizer() throws {
        let surface = unsafe recorder.makeOffscreenSurface(width, height, .standard)
        try #require(unsafe surface.isValid())
        unsafe drawShapes(surface.getCanvas())
        try #require(submit(serial: 1))
        let drawn = try #require(unsafe read(surface))
        let reference = try #require(rasterize(drawShapes))
        #expect(mismatches(drawn, reference) == [])
        #expect(unsafe device.takeErrors().isEmpty)
    }

    @Test func anUploadedImageDrawsItsPixels() throws {
        // A 4 by 4 tile: red on its left half, blue on its right.
        let red: [UInt8] = [255, 0, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        let tile = (0..<4).flatMap { _ in red + red + blue + blue }
        let image = unsafe recorder.makeTextureImage(
            nucleus.skia.makeRasterImageRGBA(4, 4, tile.span))
        try #require(unsafe image.isValid())
        let surface = unsafe recorder.makeOffscreenSurface(8, 8, .standard)
        try #require(unsafe surface.isValid())
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.clear(color(0, 0, 0, 1))
        unsafe canvas.drawImage(image, rect(2, 2, 4, 4), 1)
        try #require(submit(serial: 1))
        let pixels = try #require(unsafe read(surface))
        for y in 0..<8 {
            for x in 0..<8 {
                let inside = (2..<6).contains(x) && (2..<6).contains(y)
                let expected = !inside ? [0, 0, 0, 255] : x < 4 ? red : blue
                #expect(pixel(pixels, x: x, y: y, width: 8) == expected, "pixel (\(x), \(y))")
            }
        }
        #expect(unsafe device.takeErrors().isEmpty)
    }

    @Test func textMatchesTheCPURasterizer() throws {
        let surface = unsafe recorder.makeOffscreenSurface(width, height, .standard)
        try #require(unsafe surface.isValid())
        unsafe drawText(surface.getCanvas())
        try #require(submit(serial: 1))
        let drawn = try #require(unsafe read(surface))
        let reference = try #require(rasterize(drawText))
        // Text covered pixels at all, and Graphite's glyph atlas holds the
        // masks the CPU rasterizer draws.
        let covered = reference.indices.filter { $0 % 4 == 0 && reference[$0] < 255 }.count
        #expect(covered > 20, "the reference drew \(covered) text pixels")
        #expect(mismatches(drawn, reference, tolerance: 2) == [])
        #expect(unsafe device.takeErrors().isEmpty)
    }

    @Test func submissionsCompleteInOrder() throws {
        for serial: UInt64 in 1...4 {
            let surface = unsafe recorder.makeOffscreenSurface(16, 16, .standard)
            unsafe surface.getCanvas().clear(color(Float(serial) / 4, 0, 0, 1))
            try #require(submit(serial: serial))
            #expect(unsafe context.pollCompletedSubmissionSerial() >= serial)
        }
        #expect(unsafe context.failedSubmissionCallbackCount() == 0)
    }

    @Test func aLostDeviceFailsLaterSubmissions() throws {
        unsafe device.loseDevice()
        #expect(unsafe device.isLost())
        let surface = unsafe recorder.makeOffscreenSurface(16, 16, .standard)
        unsafe surface.getCanvas().clear(color(1, 0, 0, 1))
        let recording = unsafe recorder.snapRecording()
        #expect(unsafe !context.submitAsync(recording, 1).isOk())
        #expect(unsafe !nucleus.skia.makeGraphiteDawnContext(device).isValid())
    }

    // MARK: - Scenes

    private let width: Int32 = 64
    private let height: Int32 = 64

    /// Shapes whose every pixel the CPU rasterizer and the GPU agree on:
    /// edges on pixel boundaries, and a path drawn without antialiasing.
    private func drawShapes(_ canvas: nucleus.skia.Canvas) {
        unsafe canvas.clear(color(1, 1, 1, 1))
        unsafe canvas.drawRect(rect(4, 4, 24, 16), color(1, 0, 0, 1))
        unsafe canvas.drawRect(rect(32, 8, 20, 40), color(0, 0.5, 0, 1))
        var paint = nucleus.skia.Paint()
        paint.color = color(0, 0, 1, 1)
        paint.antialias = false
        let move = UInt8(nucleus.skia.PathVerb.move.rawValue)
        let line = UInt8(nucleus.skia.PathVerb.line.rawValue)
        let close = UInt8(nucleus.skia.PathVerb.close.rawValue)
        let verbs: [UInt8] = [move, line, line, close]
        let points: [Float] = [8, 56, 28, 28, 28, 56]
        let path = nucleus.skia.makePath(verbs.span, points.span, false)
        unsafe canvas.drawPath(path, paint)
    }

    private func drawText(_ canvas: nucleus.skia.Canvas) {
        unsafe canvas.clear(color(1, 1, 1, 1))
        unsafe canvas.drawTextSample(rect(4, 24, 56, 32), color(0, 0, 0, 1), 1)
    }

    // MARK: - Support

    private func rasterize(_ draw: (nucleus.skia.Canvas) -> Void) -> [UInt8]? {
        let surface = unsafe nucleus.skia.makeRasterSurface(width, height)
        guard unsafe surface.isValid() else { return nil }
        draw(unsafe surface.getCanvas())
        var pixels = [UInt8](repeating: 0, count: Int(width * height) * 4)
        var span = pixels.mutableSpan
        return unsafe surface.readPixelsRGBA(&span, width * 4) ? pixels : nil
    }

    /// The pixels where any channel differs by more than `tolerance`.
    private func mismatches(
        _ drawn: [UInt8], _ reference: [UInt8], tolerance: Int = 0
    ) -> [String] {
        var found: [String] = []
        for index in stride(from: 0, to: reference.count, by: 4) {
            let differs = (0..<4).contains {
                abs(Int(drawn[index + $0]) - Int(reference[index + $0])) > tolerance
            }
            if differs, found.count < 8 {
                let x = index / 4 % Int(width)
                let y = index / 4 / Int(width)
                let got = Array(drawn[index..<index + 4])
                let expected = Array(reference[index..<index + 4])
                found.append("(\(x), \(y)): \(got) for \(expected)")
            }
        }
        return found
    }

    private func submit(serial: UInt64) -> Bool {
        let recording = unsafe recorder.snapRecording()
        guard unsafe recording.isValid(), unsafe context.submitAsync(recording, serial).isOk()
        else { return false }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while unsafe context.pollCompletedSubmissionSerial() < serial {
            guard ContinuousClock.now < deadline else { return false }
            Sleep(1)
        }
        return true
    }

    private func read(_ surface: nucleus.skia.Surface) -> [UInt8]? {
        let width = Int(unsafe surface.width())
        let height = Int(unsafe surface.height())
        let readback = unsafe context.beginSurfaceReadbackRGBA(surface)
        guard unsafe readback.isValid() else { return nil }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while unsafe !readback.isComplete() {
            guard ContinuousClock.now < deadline else { return nil }
            _ = unsafe context.pollCompletedSubmissionSerial()
            Sleep(1)
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let status = pixels.withUnsafeMutableBufferPointer {
            unsafe readback.copyPixels(.init($0), Int32(width * 4))
        }
        return status == .ok ? pixels : nil
    }

    private func pixel(_ pixels: [UInt8], x: Int, y: Int, width: Int) -> [UInt8] {
        let offset = (y * width + x) * 4
        return Array(pixels[offset..<offset + 4])
    }

    private func color(_ r: Float, _ g: Float, _ b: Float, _ a: Float) -> nucleus.skia.Color {
        var value = nucleus.skia.Color()
        value.r = r
        value.g = g
        value.b = b
        value.a = a
        return value
    }

    private func rect(
        _ x: Float, _ y: Float, _ width: Float, _ height: Float
    ) -> nucleus.skia.RectF {
        var value = nucleus.skia.RectF()
        value.x = x
        value.y = y
        value.width = width
        value.height = height
        return value
    }
}
#endif
