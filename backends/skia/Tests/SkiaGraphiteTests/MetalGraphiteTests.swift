#if canImport(Metal)
import Darwin
import Metal
import SkiaGraphiteBridge
import Testing

/// Graphite on the Metal backend: context creation over a system device,
/// offscreen drawing read back through Graphite, and borrowed Metal textures
/// wrapped as render targets and as sampled images.
/// Owns its Graphite context and recorder for one test; neither escapes it.
@safe @Suite struct MetalGraphiteTests {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let context: nucleus.skia.GraphiteContext
    let recorder: nucleus.skia.Recorder

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
        queue = try #require(device.makeCommandQueue())
        var descriptor = unsafe nucleus.skia.MetalContextDescriptor()
        unsafe descriptor.device = UnsafeRawPointer(
            Unmanaged.passUnretained(device as AnyObject).toOpaque())
        unsafe descriptor.queue = UnsafeRawPointer(
            Unmanaged.passUnretained(queue as AnyObject).toOpaque())
        unsafe context = nucleus.skia.makeGraphiteMetalContext(descriptor)
        try #require(unsafe context.isValid(), "Graphite rejected the Metal device")
        unsafe recorder = context.makeRecorder()
        try #require(unsafe recorder.isValid())
    }

    @Test func anOffscreenDrawReadsBackThroughGraphite() throws {
        let surface = unsafe recorder.makeOffscreenSurface(8, 8, .standard)
        try #require(unsafe surface.isValid())
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.clear(color(0, 0, 1, 1))
        unsafe canvas.drawRect(rect(0, 0, 4, 8), color(1, 0, 0, 1))
        try #require(submit(serial: 1))

        let pixels = try #require(unsafe read(surface))
        #expect(pixel(pixels, x: 1, y: 3, width: 8) == [255, 0, 0, 255])
        #expect(pixel(pixels, x: 6, y: 3, width: 8) == [0, 0, 255, 255])
    }

    @Test func aWrappedMetalTextureIsARenderTarget() throws {
        let texture = try makeTexture(usage: [.renderTarget, .shaderRead])
        let surface = unsafe recorder.wrapBackendSurface(describe(texture))
        try #require(unsafe surface.isValid())
        unsafe surface.getCanvas().clear(color(0, 1, 0, 1))
        try #require(submit(serial: 1))

        var bytes: [UInt8] = [0, 0, 0, 0]
        bytes.withUnsafeMutableBytes {
            unsafe texture.getBytes(
                $0.baseAddress!, bytesPerRow: 4 * texture.width,
                from: MTLRegionMake2D(2, 2, 1, 1), mipmapLevel: 0)
        }
        #expect(bytes == [0, 255, 0, 255])
    }

    @Test func aWrappedMetalTextureSamplesIntoASurface() throws {
        let texture = try makeTexture(usage: [.shaderRead])
        let yellow: [UInt8] = [255, 255, 0, 255]
        let fill = (0..<4 * 4).flatMap { _ in yellow }
        fill.withUnsafeBytes {
            unsafe texture.replace(
                region: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: 16)
        }
        let image = unsafe recorder.wrapBackendImage(describe(texture))
        try #require(unsafe image.isValid())

        let surface = unsafe recorder.makeOffscreenSurface(4, 4, .standard)
        try #require(unsafe surface.isValid())
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.clear(color(0, 0, 0, 1))
        unsafe canvas.drawImage(image, rect(0, 0, 4, 4), 1)
        try #require(submit(serial: 1))

        let pixels = try #require(unsafe read(surface))
        #expect(pixel(pixels, x: 2, y: 2, width: 4) == [255, 255, 0, 255])
    }

    /// Every format the bridge maps wraps for sampling and as a render
    /// target: a mapped format Graphite refuses fails only when an app first
    /// presents a frame in it.
    @Test(arguments: [
        MTLPixelFormat.rgba8Unorm, .rgba8Unorm_srgb, .bgra8Unorm, .bgra8Unorm_srgb,
        .rgb10a2Unorm, .bgr10a2Unorm, .rgba16Float,
    ])
    func everyMappedFormatWraps(_ format: MTLPixelFormat) throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: 4, height: 4, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        #expect(unsafe recorder.wrapBackendImage(describe(texture)).isValid())
        #expect(unsafe recorder.wrapBackendSurface(describe(texture)).isValid())
    }

    @Test func aTextureOutsideTheWrappableFormatsIsRefused() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: 4, height: 4, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let surface = unsafe recorder.wrapBackendSurface(describe(texture))
        #expect(unsafe !surface.isValid())
    }

    /// The recording waits for one event and signals another, both on the GPU.
    /// Nothing here asks Graphite about its work, which could signal in place
    /// of the commands.
    @Test func anotherQueueReadsWhatARecordingPaintedOnceItSignals() throws {
        let texture = try makeTexture(usage: [.renderTarget, .shaderRead])
        let gate = try #require(device.makeSharedEvent())
        let painted = try #require(device.makeSharedEvent())
        defer { gate.signaledValue = 1 }
        let surface = unsafe recorder.wrapBackendSurface(describe(texture))
        try #require(unsafe surface.isValid())
        unsafe surface.getCanvas().clear(color(0, 1, 0, 1))
        let recording = unsafe recorder.snapRecording()
        try #require(unsafe recording.isValid())
        let waits = unsafe [point(gate, 1)]
        let result = unsafe context.submitWithEvents(recording, waits.span, point(painted, 7), 1)
        try #require(result.isOk())

        let bytes = try #require(device.makeBuffer(length: 4 * 4 * 4, options: .storageModeShared))
        let reader = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        reader.encodeWaitForEvent(painted, value: 7)
        let copy = try #require(reader.makeBlitCommandEncoder())
        copy.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: 4, height: 4, depth: 1), to: bytes,
            destinationOffset: 0, destinationBytesPerRow: 16, destinationBytesPerImage: 64)
        copy.endEncoding()
        reader.commit()
        #expect(painted.signaledValue == 0)

        gate.signaledValue = 1
        try #require(painted.wait(untilSignaledValue: 7, timeoutMS: 10_000))
        #expect(painted.signaledValue == 7)
        reader.waitUntilCompleted()
        let pixels = unsafe Array(UnsafeRawBufferPointer(start: bytes.contents(), count: 64))
        #expect(pixels == (0..<16).flatMap { _ in [0, 255, 0, 255] as [UInt8] })
    }

    // MARK: - Support

    private func point(
        _ event: any MTLSharedEvent, _ value: UInt64
    ) -> nucleus.skia.MetalEventPoint {
        var point = unsafe nucleus.skia.MetalEventPoint()
        unsafe point.event = UnsafeRawPointer(
            Unmanaged.passUnretained(event as AnyObject).toOpaque())
        unsafe point.value = value
        return unsafe point
    }

    private func makeTexture(usage: MTLTextureUsage) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 4, height: 4, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .shared
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    private func describe(_ texture: any MTLTexture) -> nucleus.skia.MetalTextureDescriptor {
        var descriptor = unsafe nucleus.skia.MetalTextureDescriptor()
        unsafe descriptor.texture = UnsafeRawPointer(
            Unmanaged.passUnretained(texture as AnyObject).toOpaque())
        unsafe descriptor.width = Int32(texture.width)
        unsafe descriptor.height = Int32(texture.height)
        unsafe descriptor.pixelFormat = UInt64(texture.pixelFormat.rawValue)
        unsafe descriptor.hasAlpha = true
        return unsafe descriptor
    }

    private func submit(serial: UInt64) -> Bool {
        let recording = unsafe recorder.snapRecording()
        guard unsafe recording.isValid(), unsafe context.submitAsync(recording, serial).isOk()
        else { return false }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while unsafe context.pollCompletedSubmissionSerial() < serial {
            guard ContinuousClock.now < deadline else { return false }
            sched_yield()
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
            sched_yield()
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

    private func color(
        _ r: Float, _ g: Float, _ b: Float, _ a: Float
    ) -> nucleus.skia.Color {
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
