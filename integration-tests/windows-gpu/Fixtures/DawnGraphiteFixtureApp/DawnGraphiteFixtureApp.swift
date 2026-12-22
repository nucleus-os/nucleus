import SkiaGraphiteBridge
import WinSDK
import ucrt

/// Draws through Graphite on Dawn's D3D12 device, on the GPU it runs on,
/// and exits 0 once every check passed. With no argument it draws the
/// scenes a frame is made of (solid shapes, a path, an uploaded image and
/// text), reads each back through Graphite and compares it with Skia's CPU
/// rasterizer drawing the same scene, then submits in order. `--loss` loses
/// the device and checks that drawing on it fails. `--pipelines` checks that
/// a second device compiles nothing the first one stored, and that a damaged
/// file costs only the compiles. `--memory` checks that repeated frames
/// allocate nothing more. The `--shared` checks draw one frame with
/// Direct3D 12 and Graphite in turns; see ``SharedFrames``. No lane runs
/// `--shared-timing [rounds]`, which measures those turns on a physical display.
@main
enum DawnGraphiteFixture {
    static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case nil: finish(run { $0.scenes() })
        case "--loss": finish(run { $0.loss() })
        case "--pipelines": finish(pipelines())
        case "--memory": finish(run { $0.memory() })
        case "--shared-frames": finish(sharing(SharedFrames.frames))
        case "--shared-fences": finish(sharing(SharedFrames.fences))
        case "--shared-refusals": finish(sharing(SharedFrames.refusals))
        case "--shared-cancel": finish(sharing(SharedFrames.cancel))
        case "--shared-loss": finish(sharing(SharedFrames.loss))
        case "--shared-timing":
            let rounds = CommandLine.arguments.dropFirst(2).first.flatMap { Int($0) } ?? 6
            finish(sharing { try SharedTiming.measure(rounds: rounds) })
        case let argument?: finish(["unknown argument \(argument)"])
        }
    }

    static func sharing(_ check: () throws -> [String]) -> [String] {
        do { return try check() } catch { return ["failed: \(error)"] }
    }

    /// Runs `body` on a device of its own, whose pipeline cache is at
    /// `cache` when there is one.
    static func run(cache: String? = nil, _ body: (inout Checks) -> [String]) -> [String] {
        let device = unsafe nucleus.skia.makeDawnDevice(cache)
        guard unsafe device.isValid() else { return ["Dawn opened no D3D12 hardware adapter"] }
        guard unsafe device.__d3d12DeviceUnsafe() != nil else {
            return ["the device lent no ID3D12Device"]
        }
        guard var checks = unsafe Checks(device: device) else {
            return ["Graphite rejected the Dawn device"]
        }
        return body(&checks)
    }

    static func pipelines() -> [String] {
        let path = "dawn-pipelines"
        /// Draws every scene over the cache file, checks what the cache
        /// answered and stores it.
        func draw(
            _ name: String, _ check: (nucleus.skia.DawnPipelineCacheUse, UInt64) -> Bool
        ) -> [String] {
            run(cache: path) { checks in
                var failures = checks.scenes()
                let use = unsafe checks.device.pipelineCacheUse()
                let loaded = unsafe checks.context.loadedPipelineCacheBytes()
                print(
                    "\(name): loaded \(loaded) bytes, found \(use.found), "
                        + "missed \(use.missed), stored \(use.stored)")
                if !check(use, loaded) { failures.append("\(name): unexpected cache use") }
                unsafe checks.context.syncPipelineData()
                return failures.map { "\(name): \($0)" }
            }
        }
        _ = unsafe remove(path)
        var failures = draw("cold") { $0.missed > 0 && $0.stored == $0.missed && $1 == 0 }
        failures += draw("warm") { $0.found > 0 && $0.missed == 0 && $1 > 0 }
        guard damage(path) else { return failures + ["the cache file could not be damaged"] }
        failures += draw("damaged") { $0.stored > 0 && $1 > 0 }
        failures += draw("repaired") { $0.found > 0 && $0.missed == 0 && $1 > 0 }
        _ = unsafe remove(path)
        return failures
    }

    /// Inverts one byte in every 64 of the file's second half, which keeps
    /// its size and damages compiled code and, where it falls on one, an
    /// entry's length.
    static func damage(_ path: String) -> Bool {
        var opened: UnsafeMutablePointer<FILE>?
        guard unsafe fopen_s(&opened, path, "r+b") == 0, let file = unsafe opened else {
            return false
        }
        defer { unsafe fclose(file) }
        guard unsafe fseek(file, 0, SEEK_END) == 0 else { return false }
        let size = unsafe ftell(file)
        guard size > 0 else { return false }
        for offset in stride(from: size / 2, to: size, by: 64) {
            guard unsafe fseek(file, offset, SEEK_SET) == 0 else { return false }
            let byte = unsafe fgetc(file)
            guard byte != EOF, unsafe fseek(file, offset, SEEK_SET) == 0,
                unsafe fputc(byte ^ 0xFF, file) != EOF
            else { return false }
        }
        return true
    }

    static func finish(_ failures: [String]) -> Never {
        for failure in failures { print(failure) }
        print(failures.isEmpty ? "passed" : "\(failures.count) failures")
        exit(failures.isEmpty ? 0 : 1)
    }
}

/// One Dawn device's Graphite context and recorder, for one run.
@safe struct Checks {
    let device: nucleus.skia.DawnDevice
    let context: nucleus.skia.GraphiteContext
    let recorder: nucleus.skia.Recorder
    var serial: UInt64 = 0

    init?(device: nucleus.skia.DawnDevice) {
        unsafe self.device = device
        unsafe context = nucleus.skia.makeGraphiteDawnContext(device)
        guard unsafe context.isValid() else { return nil }
        unsafe recorder = context.makeRecorder()
        guard unsafe recorder.isValid() else { return nil }
    }

    mutating func scenes() -> [String] {
        var failures: [String] = []
        failures += unsafe compare("shapes", drawShapes)
        // Graphite antialiases a slanted edge with four samples a pixel,
        // and the CPU rasterizer by its area, so a pixel the edge crosses
        // may differ by two samples. Every other pixel matches exactly.
        failures += unsafe compare("path", drawPath, edgeTolerance: 128, covering: 200)
        // Text matches within two levels a channel: the GPU blends a
        // glyph's coverage as the CPU does, rounded its own way.
        failures += unsafe compare("text", drawText, tolerance: 2, covering: 20)
        failures += image()
        failures += completion()
        if unsafe context.failedSubmissionCallbackCount() != 0 {
            failures.append("\(unsafe context.failedSubmissionCallbackCount()) submissions failed")
        }
        failures += unsafe device.takeErrors().map { "Dawn: \(String($0))" }
        return failures
    }

    /// Frames that draw the same scene allocate only while the first few
    /// fill Graphite's and Dawn's pools.
    mutating func memory() -> [String] {
        var held: [UInt64] = []
        for frame in 1...96 {
            let surface = unsafe recorder.makeOffscreenSurface(512, 512, .standard)
            guard unsafe surface.isValid() else { return ["no offscreen surface"] }
            let canvas = unsafe surface.getCanvas()
            unsafe drawShapes(canvas)
            unsafe drawPath(canvas)
            unsafe drawText(canvas)
            guard submit() else { return ["submission \(serial) did not complete"] }
            if frame % 32 == 0 { unsafe held.append(device.allocatedBytes()) }
        }
        print("allocated after 32, 64 and 96 frames: \(held) bytes")
        guard held[0] > 0 else { return ["Dawn reported no allocated memory"] }
        return held[2] > held[1] ? ["frames 65 to 96 allocated \(held[2] - held[1]) bytes"] : []
    }

    /// A lost device fails later submissions, and makes no new context.
    mutating func loss() -> [String] {
        var failures: [String] = []
        unsafe device.loseDevice()
        if unsafe !device.isLost() { failures.append("the device is not lost after loseDevice") }
        let surface = unsafe recorder.makeOffscreenSurface(16, 16, .standard)
        unsafe surface.getCanvas().clear(color(1, 0, 0, 1))
        let recording = unsafe recorder.snapRecording()
        let result = unsafe context.submitAsync(recording, 1)
        if result.status != .deviceLost {
            failures.append("a submission on the lost device returned status \(result.status)")
        }
        if unsafe !context.isDeviceLost() { failures.append("the context is not lost") }
        if unsafe context.failedSubmissionCallbackCount() != 1 {
            failures.append("the submission's completion did not report failure")
        }
        if unsafe nucleus.skia.makeGraphiteDawnContext(device).isValid() {
            failures.append("the lost device made a context")
        }
        return failures
    }

    // MARK: - Checks

    /// Draws a scene through Graphite and through the CPU rasterizer, and
    /// returns where they differ by more than `tolerance` a channel.
    /// `edgeTolerance` replaces it at the pixels the reference covers in part.
    /// `covering` is how many pixels the scene must change from white.
    private mutating func compare(
        _ name: String, _ draw: (nucleus.skia.Canvas) -> Void, tolerance: Int = 0,
        edgeTolerance: Int? = nil, covering: Int = 0
    ) -> [String] {
        let surface = unsafe recorder.makeOffscreenSurface(width, height, .standard)
        guard unsafe surface.isValid() else { return ["\(name): no offscreen surface"] }
        unsafe draw(surface.getCanvas())
        guard submit() else { return ["\(name): the submission did not complete"] }
        guard let drawn = unsafe read(surface) else { return ["\(name): readback failed"] }
        guard let reference = unsafe rasterize(draw) else { return ["\(name): no CPU reference"] }
        var failures = mismatches(
            drawn, reference, tolerance: tolerance, edgeTolerance: edgeTolerance ?? tolerance
        ).map { "\(name) \($0)" }
        let covered = stride(from: 0, to: reference.count, by: 4).filter { reference[$0] < 255 }
        if covered.count < covering {
            failures.append("\(name): the reference covered \(covered.count) pixels")
        }
        return failures
    }

    /// An uploaded image draws its own pixels where it is placed.
    private mutating func image() -> [String] {
        // A 4 by 4 tile: red on its left half, blue on its right.
        let red: [UInt8] = [255, 0, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        let tile = (0..<4).flatMap { _ in red + red + blue + blue }
        let image = unsafe recorder.makeTextureImage(
            nucleus.skia.makeRasterImageRGBA(4, 4, tile.span))
        guard unsafe image.isValid() else { return ["image: the upload failed"] }
        let surface = unsafe recorder.makeOffscreenSurface(8, 8, .standard)
        guard unsafe surface.isValid() else { return ["image: no offscreen surface"] }
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.clear(color(0, 0, 0, 1))
        unsafe canvas.drawImage(image, rect(2, 2, 4, 4), 1)
        guard submit() else { return ["image: the submission did not complete"] }
        guard let pixels = unsafe read(surface) else { return ["image: readback failed"] }
        var failures: [String] = []
        for y in 0..<8 {
            for x in 0..<8 {
                let inside = (2..<6).contains(x) && (2..<6).contains(y)
                let expected = !inside ? [0, 0, 0, 255] : x < 4 ? red : blue
                let offset = (y * 8 + x) * 4
                let got = Array(pixels[offset..<offset + 4])
                if got != expected { failures.append("image (\(x), \(y)): \(got) for \(expected)") }
            }
        }
        return Array(failures.prefix(8))
    }

    /// Submissions complete in the order they were made.
    private mutating func completion() -> [String] {
        for step in 1...4 {
            let surface = unsafe recorder.makeOffscreenSurface(16, 16, .standard)
            unsafe surface.getCanvas().clear(color(Float(step) / 4, 0, 0, 1))
            guard submit() else { return ["completion: submission \(serial) did not complete"] }
        }
        return []
    }

    // MARK: - Scenes

    private let width: Int32 = 64
    private let height: Int32 = 64

    /// Shapes whose every pixel the CPU rasterizer and the GPU agree on:
    /// edges on pixel boundaries, an L-shaped path's among them, and
    /// colors that are whole 8-bit levels, which leave nothing to round.
    private func drawShapes(_ canvas: nucleus.skia.Canvas) {
        unsafe canvas.clear(color(1, 1, 1, 1))
        unsafe canvas.drawRect(rect(4, 4, 24, 16), color(1, 0, 0, 1))
        unsafe canvas.drawRect(rect(32, 8, 20, 40), color(0, 0.6, 0, 1))
        unsafe fill(canvas, [8, 28, 14, 28, 14, 50, 28, 50, 28, 56, 8, 56])
    }

    private func drawPath(_ canvas: nucleus.skia.Canvas) {
        unsafe canvas.clear(color(1, 1, 1, 1))
        unsafe fill(canvas, [8, 56, 28, 28, 28, 56])
    }

    /// Fills the closed polygon of `points`, x and y in turn, in blue.
    private func fill(_ canvas: nucleus.skia.Canvas, _ points: [Float]) {
        var paint = nucleus.skia.Paint()
        paint.color = color(0, 0, 1, 1)
        let move = UInt8(nucleus.skia.PathVerb.move.rawValue)
        let line = UInt8(nucleus.skia.PathVerb.line.rawValue)
        let close = UInt8(nucleus.skia.PathVerb.close.rawValue)
        let lines = [UInt8](repeating: line, count: points.count / 2 - 1)
        let path = nucleus.skia.makePath(([move] + lines + [close]).span, points.span, false)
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
        unsafe draw(surface.getCanvas())
        var pixels = [UInt8](repeating: 0, count: Int(width * height) * 4)
        var span = pixels.mutableSpan
        return unsafe surface.readPixelsRGBA(&span, width * 4) ? pixels : nil
    }

    /// The first pixels where any channel differs by more than `tolerance`,
    /// or `edgeTolerance` where the reference's red is between none and full:
    /// the scenes compared by edge draw no red on white.
    private func mismatches(
        _ drawn: [UInt8], _ reference: [UInt8], tolerance: Int, edgeTolerance: Int
    ) -> [String] {
        var found: [String] = []
        for index in stride(from: 0, to: reference.count, by: 4) {
            let allowed = (1..<255).contains(reference[index]) ? edgeTolerance : tolerance
            let differs = (0..<4).contains {
                abs(Int(drawn[index + $0]) - Int(reference[index + $0])) > allowed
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

    /// Submits what the recorder holds and waits for it to complete.
    private mutating func submit() -> Bool {
        serial += 1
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
