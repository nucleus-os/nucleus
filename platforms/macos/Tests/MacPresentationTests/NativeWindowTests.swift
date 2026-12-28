#if os(macOS)
import Foundation
import FrameExecution
import Layers
import MacPresentation
import Metal
import NucleusGraphics
import NucleusPresentation
import NucleusRendering
import NucleusSynchronization
import PaintingMetal
import QuartzCore
import Renderer
import RendererMetal
import SkiaGraphiteBridge
import Testing

/// A window whose frames the native renderer draws shows what Graphite would,
/// and its host hears the same of each frame. The layers are offscreen. Such a
/// layer hands out three drawables for good, so no window here presents more.
@MainActor
@Suite(.serialized) struct NativeWindowTests {
    private struct Wake: AsyncRenderWakeSink {
        func signalRenderWork() {}
    }

    /// What the native renderer did with the frames it was asked for, and what
    /// a test does on their way. Frames count from one, on the render thread.
    private final class Script: Sendable {
        enum Outcome: Equatable, Sendable {
            /// The renderer added the presentation to this many command buffers.
            case drawn(presentations: Int)
            case refused(ComposerFailure.Reason)
        }
        private struct Log: Sendable {
            var composers = 0
            var frames = 0
            var outcomes: [Outcome] = []
        }
        private let log = Lock(Log())
        private let beforeDrawing: @Sendable (Int, MetalRenderGPU) throws(ComposerFailure) -> Void
        /// The command buffer the window hears of for the one that drew a frame.
        private let presenting: @Sendable (Int, any MTLCommandBuffer) -> any MTLCommandBuffer

        init(
            beforeDrawing:
                @escaping @Sendable (Int, MetalRenderGPU) throws(ComposerFailure) -> Void = {
                    _, _ in
                },
            presenting:
                @escaping @Sendable (Int, any MTLCommandBuffer) -> any MTLCommandBuffer = { $1 }
        ) {
            self.beforeDrawing = beforeDrawing
            self.presenting = presenting
        }

        /// How many renderers the window has had.
        var composers: Int { log.withLock { $0.composers } }
        var outcomes: [Outcome] { log.withLock { $0.outcomes } }

        var composer: WindowComposer {
            WindowComposer { [self] gpu, driver in
                guard let composer = MetalFrameComposer(gpu, driver) else { return nil }
                log.withLock { $0.composers += 1 }
                return WatchedComposer(composer, gpu, self)
            }
        }

        func nextFrame() -> Int {
            log.withLock {
                $0.frames += 1
                return $0.frames
            }
        }

        func begin(_ frame: Int, on gpu: MetalRenderGPU) throws(ComposerFailure) {
            try beforeDrawing(frame, gpu)
        }

        func reported(_ frame: Int, _ command: any MTLCommandBuffer) -> any MTLCommandBuffer {
            presenting(frame, command)
        }

        func end(_ outcome: Outcome) { log.withLock { $0.outcomes.append(outcome) } }
    }

    /// A command buffer that runs and presents as any other, and tells whoever
    /// waits for it that the GPU failed it. Metal offers no harmless way to
    /// fail one, and a real fault can take other programs' work with it.
    private final class FailedCommand: NSObject, @unchecked Sendable {
        private let command: any MTLCommandBuffer

        /// Metal's objects take messages alone, so this can stand for one.
        static func reporting(_ command: any MTLCommandBuffer) -> any MTLCommandBuffer {
            unsafe unsafeBitCast(FailedCommand(command), to: (any MTLCommandBuffer).self)
        }

        private init(_ command: any MTLCommandBuffer) { self.command = command }

        @objc var status: MTLCommandBufferStatus { .error }

        @objc(addCompletedHandler:)
        func addCompletedHandler(_ handler: @escaping @Sendable (any MTLCommandBuffer) -> Void) {
            command.addCompletedHandler { handler(Self.reporting($0)) }
        }

        override func forwardingTarget(for selector: Selector!) -> Any? { command }
    }

    private final class WatchedPresentation: MetalPresentation {
        private let presentation: any MetalPresentation
        private let frame: Int
        private let script: Script
        private(set) var count = 0

        init(_ presentation: any MetalPresentation, of frame: Int, _ script: Script) {
            self.presentation = presentation
            self.frame = frame
            self.script = script
        }

        func add(to command: any MTLCommandBuffer) -> Bool {
            guard presentation.add(to: script.reported(frame, command)) else { return false }
            count += 1
            return true
        }
    }

    private final class WatchedComposer: FrameComposer {
        private let composer: MetalFrameComposer
        private let gpu: MetalRenderGPU
        private let script: Script

        init(_ composer: MetalFrameComposer, _ gpu: MetalRenderGPU, _ script: Script) {
            self.composer = composer
            self.gpu = gpu
            self.script = script
        }

        func render(
            _ frame: PreparedFrame, as serial: UInt64, into target: MetalFrameTarget,
            history: FinalPassHistory.Target?, showing source: any ComposerSource
        ) throws(ComposerFailure) -> DrawnFrame {
            let number = script.nextFrame()
            guard let presentation = target.presentation else {
                throw ComposerFailure(.unsupported("no presentation"), isPainted: false)
            }
            let watched = WatchedPresentation(presentation, of: number, script)
            do throws(ComposerFailure) {
                try script.begin(number, on: gpu)
                let drawn = try composer.render(
                    frame, as: serial,
                    into: MetalFrameTarget(texture: target.texture, presentation: watched),
                    history: history, showing: source)
                script.end(.drawn(presentations: watched.count))
                return drawn
            } catch {
                script.end(.refused(error.reason))
                throw error
            }
        }

        var kept: any FrameKeeper { composer.kept }
        func warmup() -> @Sendable () -> Int { composer.warmup() }
        func upload(_ raster: nucleus.skia.RasterImage) -> MadeImage<SampledImage> {
            composer.upload(raster)
        }
        func finished(through graphite: UInt64) -> UInt64 { composer.finished(through: graphite) }
        func takeTime(of serial: UInt64, with graphite: SubmissionTime) -> SubmissionTime {
            composer.takeTime(of: serial, with: graphite)
        }
        func forget(output: UInt64) { composer.forget(output: output) }
        func relieveMemory() { composer.relieveMemory() }
        func shutdown() { composer.shutdown() }
    }

    /// The host's side of a window's frames.
    @MainActor private final class Observer {
        weak var output: (any MacWindowOutput)?
        /// What the UI does once while the render thread records.
        var whileRecording: ((any MacWindowOutput) -> Void)?
        nonisolated let retirements = AsyncStream<MacTickGate.Stage>.makeStream()

        nonisolated func observe(_ stage: MacTickGate.Stage) {
            if case .retirement = stage {
                retirements.continuation.yield(stage)
                return
            }
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in
                defer { done.signal() }
                guard let output, let act = whileRecording else { return }
                whileRecording = nil
                act(output)
            }
            precondition(done.wait(timeout: .now() + 10) == .success)
        }
    }

    private struct Pixels: Equatable {
        let width: Int
        let height: Int
        let format: MTLPixelFormat
        let bytes: [UInt8]

        /// How many bytes differ by more than `tolerance`.
        func differing(from other: Pixels, beyond tolerance: Int) -> Int {
            guard width == other.width, height == other.height, format == other.format else {
                return .max
            }
            return zip(bytes, other.bytes).count { abs(Int($0) - Int($1)) > tolerance }
        }

        /// The channels of one pixel of a half-float image.
        func halves(x: Int, y: Int) -> [Float] {
            precondition(format == .rgba16Float)
            return (0..<4).map { channel in
                let at = (y * width + x) * 8 + channel * 2
                return Float(Float16(bitPattern: UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8))
            }
        }
    }

    /// One retired frame.
    private struct Frame {
        let serial: UInt64
        let revision: UInt64
        let pixels: Pixels
    }

    /// An application with one window, drawn by Graphite without a script.
    @MainActor private final class TestWindow {
        let output: any MacWindowOutput
        let observer = Observer()
        private let services: MacApplicationServices
        private let context: Context
        private let root: Layer
        private let sketch: Layer
        private let end: Layer
        private let watchdog: Task<Void, any Error>
        var usage: (submitted: UInt64, completed: UInt64, failed: UInt64, outstanding: Int) {
            output.gate.usage
        }

        /// A ground, a curve that only Graphite can paint and a rounded plate
        /// with a shadow. The plate cuts the corners of the piece at its end.
        init(_ script: Script?, step: Int = 0, ground: Color = Color(0.1, 0.2, 0.3, 1)) throws {
            services = try #require(
                MacApplicationServices(wakeSink: Wake(), composer: script?.composer))
            context = try services.makeContext()
            var creation = Layers.LayerTransaction(context: context)
            root = creation.createLayer(.init(frame: .init(x: 0, y: 0, width: 256, height: 256)))
            let floor = creation.createLayer(
                .init(
                    frame: .init(x: 0, y: 0, width: 256, height: 256),
                    initialContent: .paint(try Self.fill(ground, 256, 256, in: context))))
            sketch = creation.createLayer(
                .init(
                    frame: .init(x: 6, y: 44, width: 32, height: 32),
                    initialContent: .paint(try Self.curve(step, in: context))))
            let plate = creation.createLayer(
                .init(
                    frame: .init(x: 44, y: 10, width: 48, height: 40),
                    shadow: Shadow(
                        offsetX: 2, offsetY: 3, blurRadius: 5, cornerRadius: 12, opacity: 0.6),
                    initialContent: .paint(
                        try Self.fill(Color(0.7, 0.4, 0.2, 1), 48, 40, in: context))))
            end = creation.createLayer(
                .init(
                    frame: .init(x: 28, y: 0, width: 20, height: 40),
                    initialContent: .paint(try Self.end(step, in: context))))
            try creation.insert(root)
            try creation.insert(floor, into: root)
            try creation.insert(sketch, into: root)
            try creation.insert(plate, into: root)
            try creation.insert(end, into: plate)
            try creation.setProperties(
                .init(
                    clip: .set(
                        ClipOp(rect: .init(x: 0, y: 0, width: 48, height: 40), cornerRadius: 12))),
                for: plate)
            try creation.commit()
            output = try #require(
                services.makeOutput(id: 1, layer: CAMetalLayer(), observe: observer.observe))
            observer.output = output
            watchdog = Task { [sink = observer.retirements.continuation] in
                try await Task.sleep(for: .seconds(10))
                sink.finish()
            }
        }

        private static func fill(
            _ color: Color, _ width: Float, _ height: Float, in context: Context
        ) throws -> PaintContent {
            try PaintContent.register(
                [PaintCommand(kind: .rect, w: width, h: height, color: color)],
                width: width, height: height, in: context)
        }

        private static func end(_ step: Int, in context: Context) throws -> PaintContent {
            let color = step == 0 ? Color(0.2, 0.7, 0.4, 1) : Color(0.8, 0.8, 0.3, 1)
            return try fill(color, 20, 40, in: context)
        }

        private static func curve(_ step: Int, in context: Context) throws -> PaintContent {
            var payload: [UInt8] = []
            let lift = Float(step * 6)
            let path = try #require(
                PaintPayload.append(
                    to: &payload, verbs: [.move, .cubic],
                    points: [4, 26 - lift, 12, 4, 20, 30, 28, 6 + lift]))
            return try PaintContent.register(
                [
                    PaintCommand(
                        kind: .path, x: 2, y: 2, w: 28, h: 28, strokeWidth: 2.5,
                        color: Color(r: 0.9, g: 0.6, b: 0.8, a: 0.9),
                        payloadOffset: path.offset, payloadLength: path.length, stroke: true)
                ], payload: payload, width: 32, height: 32, in: context)
        }

        /// Publish the scene the next time the window asks for it.
        private func publish() {
            output.onTick = { [weak self] target in
                guard let self else { return }
                output.onTick = nil
                output.publish(
                    target: target, contextID: context.id.rawValue, root: root.id.rawValue,
                    input: [])
            }
        }

        func open(width: Double = 100, height: Double = 80, scale: Double = 2) {
            publish()
            output.resize(width: width, height: height, scale: scale, maximumFPS: 60)
            output.setVisible(true)
        }

        /// Repaint two separate parts of the scene and publish it.
        func change(to step: Int) throws {
            var transaction = Layers.LayerTransaction(context: context)
            try transaction.setProperties(
                .init(content: .paint(try Self.curve(step, in: context))), for: sketch)
            try transaction.setProperties(
                .init(content: .paint(try Self.end(step, in: context))), for: end)
            try transaction.commit()
            publish()
            output.arm()
        }

        /// The next frame the GPU is done with, as its drawable holds it.
        func nextFrame() async throws -> Frame {
            var stages = observer.retirements.stream.makeAsyncIterator()
            guard
                case .retirement(let serial, let revision, let drawable) = try #require(
                    await stages.next(), "the window drew no further frame")
            else { throw CancellationError() }
            return Frame(serial: serial, revision: revision, pixels: try read(drawable.texture))
        }

        private func read(_ texture: any MTLTexture) throws -> Pixels {
            let row = texture.width * (texture.pixelFormat == .rgba16Float ? 8 : 4)
            let size = row * texture.height
            let queue = try #require(texture.device.makeCommandQueue())
            let buffer = try #require(
                texture.device.makeBuffer(length: size, options: .storageModeShared))
            let command = try #require(queue.makeCommandBuffer())
            let blit = try #require(command.makeBlitCommandEncoder())
            blit.copy(
                from: texture, sourceSlice: 0, sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                to: buffer, destinationOffset: 0, destinationBytesPerRow: row,
                destinationBytesPerImage: size)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
            let bytes = unsafe Array(
                UnsafeRawBufferPointer(start: buffer.contents(), count: size))
            return Pixels(
                width: texture.width, height: texture.height, format: texture.pixelFormat,
                bytes: bytes)
        }

        /// Wait for `condition`, which the render thread or the GPU brings about.
        func wait(until condition: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(10)
            while !condition() {
                try #require(ContinuousClock.now < limit, "the window never got there")
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        /// Close the window and end the application.
        func close() async {
            output.detach()
            services.invalidate()
            await withCheckedContinuation { continuation in
                services.whenStopped { continuation.resume() }
            }
            watchdog.cancel()
        }
    }

    /// The first frame of a window opened on `step`, which nothing kept helps.
    private func whole(
        native: Bool, step: Int = 0, width: Double = 100, height: Double = 80, scale: Double = 2
    ) async throws -> Pixels {
        let window = try TestWindow(native ? Script() : nil, step: step)
        window.open(width: width, height: height, scale: scale)
        let frame = try await window.nextFrame()
        await window.close()
        return frame.pixels
    }

    /// A repair of the kept composition fills a fresh drawable. The renderer
    /// presents each with the commands that drew it.
    @Test func aWindowShowsWhatGraphiteWould() async throws {
        let script = Script()
        let window = try TestWindow(script)
        window.open()
        let first = try await window.nextFrame()
        try window.change(to: 1)
        let second = try await window.nextFrame()
        await window.close()

        #expect(first.serial == 1 && second.serial == 2)
        #expect(second.revision > first.revision)
        #expect(script.outcomes == Array(repeating: .drawn(presentations: 1), count: 2))
        #expect(script.composers == 1)
        #expect(window.usage == (2, 2, 0, 0))

        #expect(first.pixels.differing(from: second.pixels, beyond: 2) > 0)
        #expect(try await second.pixels == whole(native: true, step: 1))
        let before = try await whole(native: false)
        let after = try await whole(native: false, step: 1)
        #expect(first.pixels.differing(from: before, beyond: 2) == 0)
        #expect(second.pixels.differing(from: after, beyond: 2) == 0)
    }

    /// The resized window declines the frame that was recorded for its old
    /// size. That frame takes no serial and shows nothing.
    @Test(arguments: [false, true])
    func aResizeDuringRecordingRefusesTheFrame(native: Bool) async throws {
        let script = Script()
        let window = try TestWindow(native ? script : nil)
        window.observer.whileRecording = {
            $0.resize(width: 90, height: 70, scale: 1, maximumFPS: 60)
        }
        window.open()
        let frame = try await window.nextFrame()
        await window.close()

        #expect(frame.serial == 1)
        #expect(window.usage == (1, 1, 0, 0))
        if native {
            #expect(script.outcomes == [.refused(.outdated), .drawn(presentations: 1)])
            #expect(script.composers == 1)
        }
        let expected = try await whole(native: native, width: 90, height: 70, scale: 1)
        #expect(frame.pixels == expected)
    }

    /// Holds a queue until it is opened.
    private struct Gate: @unchecked Sendable {
        let event: any MTLSharedEvent

        init() throws {
            event = try #require(MTLCreateSystemDefaultDevice()?.makeSharedEvent())
        }

        func hold(_ queue: any MTLCommandQueue) {
            guard let command = queue.makeCommandBuffer() else { return }
            command.encodeWaitForEvent(event, value: 1)
            command.commit()
        }

        func open() { event.signaledValue = 1 }
    }

    /// Two frames wait on the GPU while their window moves on. They keep both
    /// of its places until they complete, and only then is there a third.
    @Test func framesOfEarlierSizesCompleteLate() async throws {
        let gate = try Gate()
        defer { gate.open() }
        let script = Script(beforeDrawing: { if $0 == 1 { gate.hold($1.queue) } })
        let window = try TestWindow(script)
        window.open()
        try await window.wait { window.usage.outstanding == 1 }
        window.output.resize(width: 90, height: 70, scale: 1, maximumFPS: 60)
        try await window.wait { window.usage.outstanding == 2 }
        window.output.resize(width: 60, height: 64, scale: 2, maximumFPS: 60)
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.usage == (2, 0, 0, 2))

        gate.open()
        var sizes: [[Int]] = []
        for serial in 1...3 {
            let frame = try await window.nextFrame()
            #expect(frame.serial == UInt64(serial))
            sizes.append([frame.pixels.width, frame.pixels.height])
            if serial == 3 {
                #expect(try await frame.pixels == whole(native: true, width: 60, height: 64))
            }
        }
        await window.close()
        #expect(sizes == [[200, 160], [90, 70], [120, 128]])
        #expect(script.outcomes == Array(repeating: .drawn(presentations: 1), count: 3))
        #expect(window.usage == (3, 3, 0, 0))
    }

    /// Closing a window waits for none of its frames. The application does
    /// before it ends, and hears of each.
    @Test func aClosedWindowsFrameStillCompletes() async throws {
        let gate = try Gate()
        defer { gate.open() }
        let window = try TestWindow(
            Script(beforeDrawing: { if $0 == 1 { gate.hold($1.queue) } }))
        window.open()
        try await window.wait { window.usage.outstanding == 1 }
        window.output.detach()
        #expect(window.usage == (1, 0, 0, 1))
        gate.open()
        await window.close()
        #expect(window.usage == (1, 1, 0, 0))
    }

    /// Nothing new is published after the failure, so the window has to ask for
    /// the frame itself. The renderer that lost one gives way to another, which
    /// draws all of it.
    @Test func aFailedFrameIsDrawnAgain() async throws {
        let script = Script(
            beforeDrawing: { frame, _ throws(ComposerFailure) in
                guard frame == 2 else { return }
                throw ComposerFailure(
                    .device("submissionFailed"), isPainted: false, isContextUsable: false)
            },
            presenting: { $0 == 1 ? FailedCommand.reporting($1) : $1 })
        let window = try TestWindow(script)
        window.open()
        let failed = try await window.nextFrame()
        let drawn = try await window.nextFrame()
        await window.close()

        #expect(failed.serial == 1 && drawn.serial == 2)
        #expect(drawn.revision == failed.revision)
        #expect(
            script.outcomes == [
                .drawn(presentations: 1), .refused(.device("submissionFailed")),
                .drawn(presentations: 1),
            ])
        #expect(script.composers == 2)
        #expect(window.usage == (2, 1, 1, 0))
        #expect(try await drawn.pixels == whole(native: true))
    }

    /// A color beyond sRGB moves the window to drawables that hold it.
    @Test func anExtendedColorReachesAnExtendedDrawable() async throws {
        var shown: [Pixels] = []
        for native in [true, false] {
            let window = try TestWindow(
                native ? Script() : nil, ground: Color(1.5, 0.5, 0.25, 1, in: .extendedSRGB))
            window.output.setHeadroom(2)
            window.open()
            let frame = try await window.nextFrame()
            await window.close()
            #expect(window.usage == (1, 1, 0, 0))
            shown.append(frame.pixels)
        }
        try #require(shown.allSatisfy { $0.format == .rgba16Float })
        let (native, graphite) = (shown[0].halves(x: 4, y: 4), shown[1].halves(x: 4, y: 4))
        #expect(native[0] > 1.4)
        #expect(zip(native, graphite).allSatisfy { abs($0 - $1) < 0.01 })
    }
}
#endif
