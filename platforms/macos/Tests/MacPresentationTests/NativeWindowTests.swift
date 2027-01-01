#if os(macOS)
import Foundation
import FrameExecution
import Layers
import ApplePresentation
import Metal
import BitmeadowGraphics
import BitmeadowPresentation
import BitmeadowRendering
import BitmeadowSynchronization
import PaintingMetal
import QuartzCore
import Renderer
import RendererMetal
import SkiaGraphiteBridge
import Testing

/// A window shows each change as one opened on it would, and its host hears of
/// each frame. The layers are offscreen. Such a layer hands out three drawables
/// for good, so no window here presents more.
@MainActor
@Suite(.serialized) struct NativeWindowTests {
    /// What the renderer did with the frames it was asked for, and what a test
    /// does on their way. Frames count from one, on the render thread.
    private final class Script: Sendable {
        enum Outcome: Equatable, Sendable {
            /// The renderer had the window admit the frame this many times.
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
        /// The frame that the window hears the GPU failed, though it did not.
        /// Metal offers no harmless way to fail one, and a real fault can take
        /// other programs' work with it.
        private let failing: Int?

        init(
            beforeDrawing:
                @escaping @Sendable (Int, MetalRenderGPU) throws(ComposerFailure) -> Void = {
                    _, _ in
                },
            failing: Int? = nil
        ) {
            self.beforeDrawing = beforeDrawing
            self.failing = failing
        }

        /// How many renderers the window has had.
        var composers: Int { log.withLock { $0.composers } }
        var outcomes: [Outcome] { log.withLock { $0.outcomes } }

        func makeComposer(
            _ gpu: MetalRenderGPU, _ driver: FrameDriver
        ) -> (any FrameComposer<MetalFrameTarget>)? {
            guard let composer = MetalFrameComposer(gpu, driver) else { return nil }
            log.withLock { $0.composers += 1 }
            return WatchedComposer(composer, gpu, self)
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

        func fails(_ frame: Int) -> Bool { frame == failing }

        func end(_ outcome: Outcome) { log.withLock { $0.outcomes.append(outcome) } }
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

        var residency: any MTLResidencySet { presentation.residency }

        func admit() -> Admission? {
            guard let (drawable, presents, completed) = presentation.admit() else { return nil }
            count += 1
            let fails = script.fails(frame)
            return (drawable, presents, { completed(fails ? nil : $0) })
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
            history: FinalPassHistory.Target?, copies: [ComposerCopy<MetalFrameTarget>],
            showing source: any ComposerSource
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
                    history: history, copies: copies, showing: source)
                script.end(.drawn(presentations: watched.count))
                return drawn
            } catch {
                script.end(.refused(error.reason))
                throw error
            }
        }

        func copy(
            _ copies: [ComposerCopy<MetalFrameTarget>], of subject: ComposerSubject,
            as serial: UInt64, showing source: any ComposerSource
        ) throws(ComposerFailure) -> DrawnCopies {
            try composer.copy(copies, of: subject, as: serial, showing: source)
        }

        var kept: any FrameKeeper { composer.kept }
        func makeKept(_ format: CompositionFormat) -> MadeImage<AnyObject> {
            composer.makeKept(format)
        }
        func warmup() -> @Sendable () -> Int { composer.warmup() }
        func upload(_ raster: bitmeadow.skia.RasterImage) -> MadeImage<SampledImage> {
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
        weak var output: (any AppleWindowOutput)?
        /// What the UI does once while the render thread records.
        var whileRecording: ((any AppleWindowOutput) -> Void)?
        nonisolated let retirements = AsyncStream<AppleTickGate.Stage>.makeStream()
        nonisolated let links = Lock(0)
        nonisolated let ticks = Lock(0)
        nonisolated let checks = Lock(0)
        nonisolated let acquisition = Lock<(@Sendable () -> Void)?>(nil)
        nonisolated let checked = Lock<UInt64>(0)
        nonisolated let independent = Lock<UInt64>(0)

        nonisolated func observe(_ stage: AppleTickGate.Stage) {
            if case .tick = stage {
                ticks.withLock { $0 += 1 }
                return
            }
            if case .acquiring = stage {
                acquisition.withLock { $0 }?()
                return
            }
            if case .independent(let revision) = stage {
                independent.withLock { $0 = revision }
                checked.withLock { $0 = revision }
                return
            }
            if case .checked(let revision) = stage {
                checks.withLock { $0 += 1 }
                checked.withLock { $0 = revision }
                return
            }
            if case .linkCreated = stage {
                links.withLock { $0 += 1 }
                return
            }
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

        /// Whether one pixel of an sRGB image shows the opaque `color`.
        func isNear(_ color: Color, x: Int, y: Int) -> Bool {
            precondition(format == .bgra8Unorm)
            let at = (y * width + x) * 4
            return zip(bytes[at..<at + 4], [color.b, color.g, color.r, 1])
                .allSatisfy { abs(Float($0) - $1 * 255) <= 1 }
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

    /// An application with one window.
    @MainActor private final class TestWindow {
        let output: any AppleWindowOutput
        let observer = Observer()
        private let services: AppleApplicationServices
        private let context: Context
        private let root: Layer
        private let sketch: Layer
        private let end: Layer
        private let watchdog: Task<Void, any Error>
        var usage: (submitted: UInt64, completed: UInt64, failed: UInt64, outstanding: Int) {
            output.gate.usage
        }

        /// A ground, a curve that only Graphite can paint, a rounded plate with
        /// a shadow, and glass over some of each. The plate cuts the corners of
        /// the piece at its end.
        init(
            _ script: Script = Script(), step: Int = 0, ground: Color = Color(0.1, 0.2, 0.3, 1),
            shared: AppleApplicationServices? = nil, id: UInt64 = 1
        ) throws {
            services = try #require(
                shared
                    ?? AppleApplicationServices(makeComposer: script.makeComposer))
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
            let glass = creation.createLayer(
                .init(
                    frame: .init(x: 30, y: 36, width: 44, height: 30),
                    backdropMaterial: BackdropMaterial(
                        material: .popover, blendingMode: .withinWindow, cornerRadius: 8,
                        opacity: 1, tint: Color(0.9, 0.9, 1, 0.3))))
            try creation.insert(root)
            try creation.insert(floor, into: root)
            try creation.insert(sketch, into: root)
            try creation.insert(plate, into: root)
            try creation.insert(end, into: plate)
            try creation.insert(glass, into: root)
            try creation.setProperties(
                .init(
                    clip: .set(
                        ClipOp(rect: .init(x: 0, y: 0, width: 48, height: 40), cornerRadius: 12))),
                for: plate)
            try creation.commit()
            // Only this pixel comparison blits from a retired drawable.
            let layer = CAMetalLayer()
            layer.framebufferOnly = false
            output = try #require(
                services.makeOutput(id: id, layer: layer, observe: observer.observe))
            observer.output = output
            watchdog = Task { [sink = observer.retirements.continuation] in
                try await Task.sleep(for: patience)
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

        var deliveries = 0
        var held: FrameTarget?
        var holdFirst = false

        func reply(_ target: FrameTarget) {
            output.publish(
                target: target, contextID: context.id.rawValue, root: root.id.rawValue,
                input: [])
        }

        /// Publish the scene the next time the window asks for it.
        private func publish() {
            output.onTick = { [weak self] target in
                guard let self else { return }
                deliveries += 1
                if holdFirst && deliveries == 1 {
                    held = target
                    return
                }
                if !holdFirst { output.onTick = nil }
                reply(target)
            }
        }

        func open(width: Double = 100, height: Double = 80, scale: Double = 2) {
            publish()
            output.resize(width: width, height: height, scale: scale, maximumFPS: 60)
            output.setVisible(true)
        }

        /// Repaint two separate parts of the scene.
        func edit(to step: Int) throws {
            var transaction = Layers.LayerTransaction(context: context)
            try transaction.setProperties(
                .init(content: .paint(try Self.curve(step, in: context))), for: sketch)
            try transaction.setProperties(
                .init(content: .paint(try Self.end(step, in: context))), for: end)
            try transaction.commit()
        }

        func installPicture() throws -> UInt64 {
            let handle = try context.runtimeHost.operations.imageRegistrar.register(
                pixels: [255, 0, 0, 255], width: 1, height: 1, rowStride: 4,
                order: .rgba, isPremultiplied: true)
            let paint = try PaintContent.register(
                [PaintCommand(kind: .image, w: 20, h: 40, imageHandle: handle)],
                width: 20, height: 40, in: context)
            var transaction = Layers.LayerTransaction(context: context)
            try transaction.setProperties(.init(content: .paint(paint)), for: end)
            try transaction.commit()
            return handle
        }

        func releasePicture(_ handle: UInt64) {
            context.runtimeHost.lifecycle.imageLifecycle.release(
                resourceHostHandle: context.commitSink.resourceHostHandle, handle: handle)
        }

        func animate() throws {
            var transaction = Layers.LayerTransaction(context: context)
            try transaction.setProperties(.init(opacity: 0), for: root)
            try transaction.add(
                .scalar(
                    keyPath: .opacity, from: 1, to: 0, duration: 60, curve: .linear,
                    id: 1, completionToken: 0), to: root)
            try transaction.commit()
            publish()
            output.arm()
        }

        func change(to step: Int) throws {
            try edit(to: step)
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
            let limit = ContinuousClock.now + patience
            while !condition() {
                try #require(ContinuousClock.now < limit, "the window never got there")
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        func detach() {
            output.detach()
            watchdog.cancel()
        }

        /// Close the window and end the application.
        func close() async {
            detach()
            services.invalidate()
            await withCheckedContinuation { continuation in
                services.whenStopped { continuation.resume() }
            }
        }
    }

    /// The first frame of a window opened on `step`, which nothing kept helps.
    private func whole(
        step: Int = 0, width: Double = 100, height: Double = 80, scale: Double = 2
    ) async throws -> Pixels {
        let window = try TestWindow(step: step)
        window.open(width: width, height: height, scale: scale)
        let frame = try await window.nextFrame()
        await window.close()
        return frame.pixels
    }

    /// A repair of the kept composition fills a fresh drawable. The renderer
    /// presents each with the commands that drew it.
    @Test func aWindowShowsAChangeAsANewOneWould() async throws {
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
        #expect(try await first.pixels == whole())
        #expect(try await second.pixels == whole(step: 1))
        // The ground, and the plate's end before and after it changes color.
        for pixels in [first.pixels, second.pixels] {
            #expect(pixels.isNear(Color(0.1, 0.2, 0.3, 1), x: 8, y: 8))
        }
        #expect(first.pixels.isNear(Color(0.2, 0.7, 0.4, 1), x: 160, y: 40))
        #expect(second.pixels.isNear(Color(0.8, 0.8, 0.3, 1), x: 160, y: 40))
    }

    @Test func publicationPressureReturnsEveryVisibleWindowItsTurn() async throws {
        let shared = try #require(AppleApplicationServices())
        let active = try TestWindow(shared: shared)
        let peers = try (2...7).map { try TestWindow(shared: shared, id: UInt64($0)) }
        for peer in peers {
            peer.holdFirst = true
            peer.open()
        }
        try await active.wait { peers.allSatisfy { $0.held != nil } }
        // While the render owner holds one snapshot, publish more than
        // the remaining three credits. Hide the last blocked publisher.
        active.observer.whileRecording = { _ in
            for peer in peers {
                if let target = peer.held { peer.reply(target) }
            }
            peers.last?.output.setVisible(false)
        }
        active.open()
        _ = try await active.nextFrame()
        for peer in peers.dropLast() {
            _ = try await peer.nextFrame()
        }
        let hidden = try #require(peers.last)
        #expect(hidden.usage.submitted == 0)
        #expect(hidden.deliveries == 1)
        #expect(peers[3].deliveries >= 2 && peers[4].deliveries >= 2)
        hidden.output.setVisible(true)
        _ = try await hidden.nextFrame()
        try await Task.sleep(for: .milliseconds(100))
        for (index, peer) in ([active] + peers).enumerated() {
            print(
                "pressure window=\(index + 1) deliveries=\(peer.deliveries)",
                "ticks=\(peer.observer.ticks.withLock { $0 })",
                "checks=\(peer.observer.checks.withLock { $0 }) submitted=\(peer.usage.submitted)")
            #expect(peer.usage == (1, 1, 0, 0))
        }
        for peer in peers { peer.detach() }
        await active.close()
    }

    @Test func aHiddenConsumerReturnsDecodeCreditThroughAVisiblePeer() async throws {
        let shared = try #require(AppleApplicationServices())
        let visible = try TestWindow(shared: shared)
        let hidden = try TestWindow(shared: shared, id: 2)
        let handle = try hidden.installPicture()
        defer { hidden.releasePicture(handle) }
        visible.open()
        _ = try await visible.nextFrame()
        try await visible.wait { visible.observer.checks.withLock { $0 } > 0 }
        let checks = visible.observer.checks.withLock { $0 }
        // Revoke admission before recording starts the decode. The
        // completion must reach a live output without another UI turn.
        hidden.observer.whileRecording = { $0.setVisible(false) }
        hidden.open()
        try await visible.wait { visible.observer.checks.withLock { $0 } > checks }
        #expect(visible.observer.independent.withLock { $0 } > 0)
        #expect(visible.usage.submitted == 1)
        #expect(hidden.usage.submitted == 0)
        hidden.output.setVisible(true)
        let restored = try await hidden.nextFrame()
        #expect(restored.pixels.isNear(Color(1, 0, 0, 1), x: 160, y: 40))
        hidden.detach()
        await visible.close()
    }

    @Test func aDecodedPictureNeedsNoNewPublication() async throws {
        let shared = try #require(AppleApplicationServices())
        let quiet = try TestWindow(shared: shared)
        let active = try TestWindow(shared: shared, id: 2)
        let handle = try active.installPicture()
        defer { active.releasePicture(handle) }
        quiet.open()
        _ = try await quiet.nextFrame()
        var extraTurns = 0
        quiet.output.onTick = { _ in extraTurns += 1 }
        active.open()
        let first = active.output.onTick
        active.output.onTick = { target in
            first?(target)
            active.output.onTick = { _ in extraTurns += 1 }
        }
        let initial = try await active.nextFrame()
        let ready = try await active.nextFrame()
        #expect(initial.revision == ready.revision)
        #expect(initial.pixels != ready.pixels)
        #expect(ready.pixels.isNear(Color(1, 0, 0, 1), x: 160, y: 40))
        #expect(quiet.usage.submitted == 1)
        #expect(extraTurns == 0)
        quiet.detach()
        await active.close()
    }

    @Test func onlyChangedWindowsSubmitASharedRevision() async throws {
        let shared = try #require(AppleApplicationServices())
        let active = try TestWindow(shared: shared)
        let quiet = try TestWindow(shared: shared, id: 2)
        active.open()
        _ = try await active.nextFrame()
        quiet.open()
        let baseline = try await quiet.nextFrame()
        try active.change(to: 1)
        let edit = try await active.nextFrame()
        try await quiet.wait { quiet.observer.checked.withLock { $0 } == edit.revision }
        #expect(quiet.usage.submitted == 1)
        #expect(quiet.observer.independent.withLock { $0 } == edit.revision)

        // A different publisher can carry this window's edit, too.
        try quiet.edit(to: 1)
        try active.change(to: 0)
        let publication = try await active.nextFrame()
        let changed = try await quiet.nextFrame()
        #expect(changed.revision == publication.revision)
        #expect(changed.pixels != baseline.pixels)
        #expect(changed.pixels == edit.pixels)
        quiet.detach()
        await active.close()
        #expect(quiet.usage == (2, 2, 0, 0))
    }

    @Test func aHiddenPeerRestoresEditsFromAnotherPublisher() async throws {
        let shared = try #require(AppleApplicationServices())
        let active = try TestWindow(shared: shared)
        let quiet = try TestWindow(shared: shared, id: 2)
        active.open()
        _ = try await active.nextFrame()
        quiet.open()
        _ = try await quiet.nextFrame()
        quiet.output.setVisible(false)
        try quiet.edit(to: 1)
        try active.change(to: 1)
        let edit = try await active.nextFrame()
        #expect(quiet.usage.submitted == 1)
        quiet.output.setVisible(true)
        let restored = try await quiet.nextFrame()
        #expect(restored.revision == edit.revision)
        #expect(restored.pixels == edit.pixels)
        quiet.detach()
        await active.close()
    }

    @Test func hiddenSurfaceReplacementPreservesCurrentPixelsAndRetirement() async throws {
        let shared = try #require(AppleApplicationServices())
        let active = try TestWindow(shared: shared)
        let quiet = try TestWindow(shared: shared, id: 2)
        active.open()
        _ = try await active.nextFrame()
        quiet.open()
        _ = try await quiet.nextFrame()
        for step in 1...8 {
            quiet.output.setVisible(false)
            let replacement = CAMetalLayer()
            replacement.framebufferOnly = false
            quiet.output.replaceLayer(replacement)
            shared.relieveMemory()
            try quiet.edit(to: step)
            // Unattached layers never return their three drawables. Give
            // the publisher a fresh layer too, with its new UI turn armed.
            active.output.setVisible(false)
            let publisher = CAMetalLayer()
            publisher.framebufferOnly = false
            active.output.replaceLayer(publisher)
            try active.change(to: step)
            active.output.setVisible(true)
            let edited = try await active.nextFrame()
            print(
                "replacement \(step) published \(edited.revision) hidden submissions \(quiet.usage.submitted)"
            )
            #expect(quiet.usage.submitted == UInt64(step))
            quiet.output.setVisible(true)
            let current = try await quiet.nextFrame()
            #expect(current.pixels == edited.pixels)
            #expect(current.revision == edited.revision)
        }
        quiet.detach()
        await active.close()
        #expect(quiet.usage == (9, 9, 0, 0))
    }

    @Test func animationLeavesAnIndependentWindowIdle() async throws {
        let shared = try #require(AppleApplicationServices())
        let active = try TestWindow(shared: shared)
        let peers = try (2...4).map { try TestWindow(shared: shared, id: UInt64($0)) }
        active.open()
        _ = try await active.nextFrame()
        for peer in peers {
            peer.open()
            _ = try await peer.nextFrame()
        }
        let before = peers.map { $0.observer.ticks.withLock { $0 } }
        try active.animate()
        let movement = try await active.nextFrame()
        try await active.wait { active.usage.completed == 3 }
        for (peer, ticks) in zip(peers, before) {
            #expect(peer.observer.independent.withLock { $0 } == movement.revision)
            #expect(peer.observer.ticks.withLock { $0 } == ticks)
            #expect(peer.usage.submitted == 1)
            peer.detach()
        }
        await active.close()
    }

    @Test func aBlockedTransitionDoesNotHoldAnotherWindow() async throws {
        let shared = try #require(AppleApplicationServices())
        let moving = try TestWindow(shared: shared)
        let peer = try TestWindow(shared: shared, id: 2)
        moving.open()
        _ = try await moving.nextFrame()
        peer.open()
        _ = try await peer.nextFrame()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let started = Lock(false)
        moving.observer.acquisition.withLock {
            $0 = {
                started.withLock { $0 = true }
                #expect(release.wait(timeout: .now() + 10) == .success)
            }
        }
        moving.output.setTransitioning(true)
        moving.open(width: 115)
        try await moving.wait { started.withLock { $0 } }
        try peer.change(to: 1)
        _ = try await peer.nextFrame()
        moving.output.setTransitioning(false)
        moving.open(width: 130)
        release.signal()
        let restored = try await moving.nextFrame()
        #expect(restored.pixels.width == 260)
        #expect(moving.observer.links.withLock { $0 } == 2)
        #expect(moving.usage.submitted == 2)
        peer.detach()
        await moving.close()
    }

    @Test func aMovingWindowGivesItsFrameToWhoeverMovesIt() async throws {
        let window = try TestWindow()
        window.open()
        _ = try await window.nextFrame()
        window.output.setTransitioning(true)
        window.open(width: 120)
        #expect(window.output.layOutTransition())
        let frame = try #require(window.output.takeTransitionFrame(waiting: true))
        #expect(frame.pixels == CGSize(width: 240, height: 160))
        frame.present()
        // The queued turn finds this size laid out already.
        #expect(!window.output.layOutTransition())
        let drawn = try await window.nextFrame()
        await window.close()
        #expect(window.deliveries == 2)
        #expect(try await drawn.pixels == whole(width: 120))
    }

    @Test func aMovingFrameNobodyWaitedForIsAnnounced() async throws {
        let window = try TestWindow()
        window.open()
        _ = try await window.nextFrame()
        var announced = false
        window.output.onTransitionFrame = { announced = true }
        window.output.setTransitioning(true)
        window.open(width: 120)
        try await window.wait { announced }
        let frame = try #require(window.output.takeTransitionFrame(waiting: false))
        #expect(frame.pixels.width == 240)
        #expect(window.output.takeTransitionFrame(waiting: false) == nil)
        await window.close()
    }

    @Test func aRestingWindowLetsGoOfAFrameOfItsMovement() async throws {
        let window = try TestWindow()
        window.open()
        _ = try await window.nextFrame()
        var announced = false
        window.output.onTransitionFrame = { announced = true }
        window.output.setTransitioning(true)
        window.open(width: 120)
        try await window.wait { announced }
        window.output.setTransitioning(false)
        #expect(window.output.takeTransitionFrame(waiting: false) == nil)
        let resting = try await window.nextFrame()
        await window.close()
        #expect(resting.pixels.width == 240)
    }

    @Test func aNewerSizeReplacesALayoutWhoseDrawableHasNotCome() async throws {
        let window = try TestWindow()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let started = Lock(false)
        window.observer.acquisition.withLock {
            $0 = {
                started.withLock { $0 = true }
                #expect(release.wait(timeout: .now() + 10) == .success)
            }
        }
        window.output.setTransitioning(true)
        window.open(width: 110)
        try await window.wait { started.withLock { $0 } }
        window.observer.acquisition.withLock { $0 = nil }
        window.open(width: 120)
        window.open(width: 130)
        release.signal()
        let frame = try await window.nextFrame()
        await window.close()
        #expect(window.deliveries == 2)
        #expect(window.usage.submitted == 1)
        #expect(try await frame.pixels == whole(width: 130))
    }

    @Test func aMovingEdgeDoesNotCancelTheDrawableBeingRecorded() async throws {
        let window = try TestWindow()
        window.observer.whileRecording = { _ in window.open(width: 140) }
        window.output.setTransitioning(true)
        window.open(width: 120)
        let first = try await window.nextFrame()
        let last = try await window.nextFrame()
        await window.close()
        #expect(first.pixels.width == 240)
        #expect(last.pixels.width == 280)
    }

    @Test func changingScaleDuringATransitionStillRevokesRecording() async throws {
        let script = Script()
        let window = try TestWindow(script)
        window.observer.whileRecording = { _ in window.open(width: 140, scale: 1) }
        window.output.setTransitioning(true)
        window.open(width: 120)
        let frame = try await window.nextFrame()
        await window.close()
        #expect(script.outcomes == [.refused(.outdated), .drawn(presentations: 1)])
        #expect(frame.pixels.width == 140)
    }

    @Test func geometryHandsTheLayerBackToTheDisplayLink() async throws {
        let window = try TestWindow()
        window.open()
        _ = try await window.nextFrame()
        window.output.setTransitioning(true)
        window.open(width: 120)
        let during = try await window.nextFrame()
        #expect(during.pixels.width == 240)
        #expect(window.observer.links.withLock { $0 } == 1)
        window.output.setTransitioning(false)
        window.open()
        let restored = try await window.nextFrame()
        await window.close()
        #expect(window.observer.links.withLock { $0 } == 2)
        #expect(window.usage == (3, 3, 0, 0))
        #expect(restored.pixels.width == 200)
    }

    @Test func duplicateGeometryPreservesRecording() async throws {
        let script = Script()
        let window = try TestWindow(script)
        window.observer.whileRecording = {
            $0.resize(width: 100, height: 80, scale: 2, maximumFPS: 60)
        }
        window.open()
        _ = try await window.nextFrame()
        await window.close()
        #expect(window.observer.links.withLock { $0 } == 1)
        #expect(script.outcomes == [.drawn(presentations: 1)])
    }

    @Test func anUnansweredTurnReturnsTheLastDrawable() async throws {
        let window = try TestWindow()
        window.open()
        _ = try await window.nextFrame()
        try window.change(to: 1)
        _ = try await window.nextFrame()
        // An offscreen layer keeps both presented images. Leave the UI
        // turn for its third slot unanswered, then request a real edit.
        var delivered = false
        window.output.onTick = { _ in delivered = true }
        window.output.arm()
        try await window.wait { delivered }
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.usage.submitted == 2)
        try window.change(to: 2)
        let final = try await window.nextFrame()
        await window.close()
        #expect(window.usage == (3, 3, 0, 0))
        #expect(try await final.pixels == whole(step: 2))
    }

    @Test func resizeWaitsForThisWindowsLayout() async throws {
        let window = try TestWindow()
        window.open()
        _ = try await window.nextFrame()
        let output = window.output
        var offered = false
        output.onTick = { _ in offered = true }
        // Same pixels, different mapping. Hold the UI reply, then reverse.
        output.resize(width: 200, height: 160, scale: 1, maximumFPS: 120)
        try await window.wait { offered }
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.usage.submitted == 1)
        output.resize(width: 100, height: 80, scale: 2, maximumFPS: 60)
        try window.change(to: 1)
        let final = try await window.nextFrame()
        await window.close()
        #expect(window.observer.links.withLock { $0 } == 1)
        #expect(window.usage == (2, 2, 0, 0))
        #expect(try await final.pixels == whole(step: 1))
    }

    /// The resized window declines the frame that was recorded for its old
    /// size. That frame takes no serial and shows nothing.
    @Test func aResizeDuringRecordingRefusesTheFrame() async throws {
        let script = Script()
        let window = try TestWindow(script)
        window.observer.whileRecording = {
            $0.resize(width: 90, height: 70, scale: 1, maximumFPS: 60)
        }
        window.open()
        let frame = try await window.nextFrame()
        await window.close()

        #expect(frame.serial == 1)
        #expect(window.usage == (1, 1, 0, 0))
        #expect(script.outcomes == [.refused(.outdated), .drawn(presentations: 1)])
        #expect(script.composers == 1)
        #expect(try await frame.pixels == whole(width: 90, height: 70, scale: 1))
    }

    /// Holds what Graphite paints, and so the frames that show it, until it is
    /// opened.
    private struct Gate: @unchecked Sendable {
        let event: any MTLSharedEvent

        init() throws {
            event = try #require(MTLCreateSystemDefaultDevice()?.makeSharedEvent())
        }

        func hold(_ gpu: MetalRenderGPU) {
            guard let command = gpu.graphiteQueue.makeCommandBuffer() else { return }
            command.encodeWaitForEvent(event, value: 1)
            command.commit()
        }

        func open() { event.signaledValue = 1 }
    }

    /// Two frames wait on the GPU while their window moves on. They keep both
    /// of its places until they complete, and only then is there a third.
    @Test(arguments: [false, true])
    func framesOfEarlierSizesCompleteLate(replaceUnderPressure: Bool) async throws {
        let gate = try Gate()
        defer { gate.open() }
        let script = Script(beforeDrawing: { if $0 == 1 { gate.hold($1) } })
        let services = try #require(AppleApplicationServices(makeComposer: script.makeComposer))
        let window = try TestWindow(shared: services)
        window.open()
        try await window.wait { window.usage.outstanding == 1 }
        window.output.resize(width: 90, height: 70, scale: 1, maximumFPS: 60)
        try await window.wait { window.usage.outstanding == 2 }
        if replaceUnderPressure {
            let layer = CAMetalLayer()
            layer.framebufferOnly = false
            window.output.replaceLayer(layer)
            services.relieveMemory()
        }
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
                #expect(try await frame.pixels == whole(width: 60, height: 64))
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
            Script(beforeDrawing: { if $0 == 1 { gate.hold($1) } }))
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
            failing: 1)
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
        #expect(try await drawn.pixels == whole())
    }

    /// A color beyond sRGB moves the window to drawables that hold it.
    @Test func anExtendedColorReachesAnExtendedDrawable() async throws {
        let window = try TestWindow(ground: Color(1.5, 0.5, 0.25, 1, in: .extendedSRGB))
        window.output.setHeadroom(2)
        window.open()
        let frame = try await window.nextFrame()
        await window.close()
        #expect(window.usage == (1, 1, 0, 0))
        try #require(frame.pixels.format == .rgba16Float)
        let shown = frame.pixels.halves(x: 4, y: 4)
        #expect(zip(shown, [1.5, 0.5, 0.25, 1]).allSatisfy { abs($0 - $1) < 0.01 }, "\(shown)")
    }
}
#endif
