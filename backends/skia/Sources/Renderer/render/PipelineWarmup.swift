internal import FrameExecution
internal import FramePlanning
import NucleusDiagnostics
internal import NucleusGraphics
internal import RenderModel
import SkiaGraphiteBridge
import Synchronization

#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif

/// Compiles, on a worker thread, the GPU pipelines for every kind of draw the
/// renderer's frames make, so no frame waits on a compile.
///
/// The worker records a catalog of frames through the frame path itself
/// (`FramePlanRenderer.composite`, the backdrop, the shadow producer, and the
/// present) on a recorder of its own, and snaps each without submitting it:
/// Graphite compiles a recording's pipelines when it snaps, into the context's
/// shared cache. A draw the renderer adds gets a catalog entry in the same
/// change; a frame that still compiles one logs the pipeline's label.
@safe final class PipelineWarmup {
    private let state: State
    private var thread: WorkerThread?

    /// Start warming `context`'s pipeline cache, after `composer`, which makes
    /// the pipelines of the composer that draws its frames, if one does. Call on
    /// the context's thread.
    init?(
        context: nucleus.skia.GraphiteContext, after composer: (@Sendable () -> Int)? = nil
    ) {
        let recorder = unsafe context.makePipelineWarmupRecorder()
        guard unsafe recorder.isValid() else { return nil }
        let state = unsafe State(context: context, recorder: recorder, composer: composer)
        guard
            let thread = unsafe WorkerThread.start(
                retainedState: Unmanaged.passRetained(state).toOpaque())
        else {
            unsafe Unmanaged.passUnretained(state).release()
            return nil
        }
        self.state = state
        self.thread = thread
    }

    deinit {
        state.cancelled.store(true, ordering: .relaxed)
        wait()
    }

    /// Block until the warm-up finishes.
    func wait() {
        thread?.join()
        thread = nil
    }

    @safe private final class State: @unchecked Sendable {
        let context: nucleus.skia.GraphiteContext
        let recorder: nucleus.skia.Recorder
        let composer: (@Sendable () -> Int)?
        let cancelled = Atomic(false)

        init(
            context: nucleus.skia.GraphiteContext, recorder: nucleus.skia.Recorder,
            composer: (@Sendable () -> Int)?
        ) {
            unsafe self.context = context
            unsafe self.recorder = recorder
            self.composer = composer
        }

        func run() {
            let clock = ContinuousClock()
            if let composer {
                let started = clock.now
                log("composer", composer(), clock.now - started)
            }
            let started = clock.now
            for range in [nucleus.skia.SurfaceRange.standard, .extended] {
                guard !cancelled.load(ordering: .relaxed) else { return }
                unsafe PipelineWarmup.warmFrames(range: range, recorder: recorder)
            }
            log("pipeline", unsafe context.warmedPipelineCount(), clock.now - started)
        }

        private func log(_ name: String, _ count: some BinaryInteger, _ elapsed: Duration) {
            NucleusLogger(subsystem: "renderer").info(
                "\(name) warm-up compiled \(count) pipelines in \(Int(elapsed / .milliseconds(1))) ms"
            )
        }
    }

    // MARK: The catalog

    /// The catalog's cells: each draw gets one, so no draw covers another and
    /// Graphite culls none of them.
    private static let cell: Float = 64
    private static let columns = 16

    /// The origin of cell `index`.
    private static func origin(_ index: Int) -> (x: Float, y: Float) {
        (Float(index % columns) * cell, Float(index / columns) * cell)
    }

    /// `rect` moved into the cell at `origin`.
    private static func placed(_ rect: PlanRect, _ origin: (x: Float, y: Float)) -> PlanRect {
        PlanRect(x: rect.x + origin.x, y: rect.y + origin.y, w: rect.w, h: rect.h)
    }

    /// One accumulator in `range`: every composite op, with and without a
    /// rounded mask, opaque and faded, whole and subset images, at whole and
    /// fractional positions, with and without a damage clip; the backdrop at
    /// every blur size; shadows; text, as paint content draws it; and the
    /// present into each scanout color type.
    /// Snaps while every surface is alive: a surface released first drops its
    /// draws.
    private static func warmFrames(
        range: nucleus.skia.SurfaceRange, recorder: nucleus.skia.Recorder
    ) {
        var ops = compositeOps()
        ops += backdropOps(firstCell: ops.count)
        // Text, opaque and faded, in the two cells after the ops.
        let textCells = [origin(ops.count), origin(ops.count + 1)]
        let rows = (ops.count + textCells.count + columns - 1) / columns
        let width = Int32(Float(columns) * cell)
        let height = Int32(Float(rows) * cell)
        // Every surface drawn into, kept until the snap.
        var surfaces: [nucleus.skia.Surface] = unsafe []
        // Images in both ranges, as client buffers and cached textures are.
        var images: [nucleus.skia.Image] = unsafe []
        for imageRange in [nucleus.skia.SurfaceRange.standard, .extended] {
            let source = unsafe recorder.makeOffscreenSurface(32, 32, imageRange)
            guard unsafe source.isValid() else { continue }
            var color = nucleus.skia.Color()
            color.r = 0.5
            color.a = 1
            unsafe source.getCanvas().clear(color)
            unsafe images.append(source.imageView())
            unsafe surfaces.append(source)
        }
        let shadows = unsafe shadowImages(recorder: recorder, range: range, surfaces: &surfaces)
        // Client buffers in a declared color space other than sRGB: Graphite
        // keys their sampling by the conversion's transfer kind, never by its
        // values or gamut. Only content draws sample a client buffer, and the
        // damage clip is a scissor, so they composite the content ops alone,
        // unclipped.
        var tagged: [nucleus.skia.Image] = unsafe []
        for space in taggedColorSpaces {
            guard let skia = space.skiaColorSpace() else { continue }
            for unsafe image in unsafe images {
                let image = unsafe image.withColorSpace(skia)
                if unsafe image.isValid() { unsafe tagged.append(image) }
            }
        }
        let sources: [(image: nucleus.skia.Image, damage: [Bool])] =
            unsafe images.map { unsafe ($0, [false, true]) } + tagged.map { unsafe ($0, [false]) }

        let contentOps = ops.filter {
            if case .textureQuad(let quad) = $0 { return quad.role == .content }
            return false
        }
        var composited: [nucleus.skia.Image] = unsafe []
        for unsafe (index, (image, damage)) in unsafe sources.enumerated() {
            let isTagged = unsafe index >= images.count
            // Each source's accumulators snap on their own, so the recording
            // never holds every accumulator at once; the first source's stay
            // for the present below.
            var batch: [nucleus.skia.Surface] = unsafe []
            defer {
                if index > 0 {
                    _ = unsafe recorder.snapRecording()
                    unsafe withExtendedLifetime(batch) {}
                }
            }
            for damaged in damage {
                let accumulator = unsafe recorder.makeOffscreenSurface(width, height, range)
                guard unsafe accumulator.isValid() else { return }
                if index == 0 {
                    unsafe surfaces.append(accumulator)
                } else {
                    unsafe batch.append(accumulator)
                }
                let canvas = unsafe accumulator.getCanvas()
                if damaged {
                    unsafe canvas.save()
                    unsafe canvas.clipRect(
                        nucleus.skia.RectF(
                            x: 2, y: 2, width: Float(width) - 4, height: Float(height) - 4),
                        false)
                }
                var black = nucleus.skia.Color()
                black.a = 1
                unsafe canvas.clear(black)
                _ = unsafe FramePlanRenderer.composite(
                    ops: isTagged ? contentOps : ops, onto: accumulator,
                    resolveTexture: { reference in
                        reference.role == .shadow ? unsafe shadows.first : unsafe image
                    },
                    resolveShadow: { _ in unsafe shadows.first })
                for (cell, alpha) in zip(textCells, [Float(1), 0.5]) where !isTagged {
                    var white = nucleus.skia.Color()
                    white.r = 1
                    white.g = 1
                    white.b = 1
                    white.a = 1
                    unsafe canvas.drawTextSample(
                        nucleus.skia.RectF(x: cell.x + 4, y: cell.y + 4, width: 56, height: 20),
                        white, alpha)
                }
                if damaged { unsafe canvas.restore() }
                if index == 0 { unsafe composited.append(accumulator.imageView()) }
            }
        }

        // The present, whole and from a source rect, each onto its own target.
        for colorType in [
            nucleus.skia.ScanoutColorType.bgra8, .rgba8, .bgra1010102, .rgba1010102, .rgbaF16,
        ] {
            for source in [nil, nucleus.skia.RectF(x: 0, y: 0, width: 48, height: 48)] {
                let target = unsafe recorder.makeOffscreenSurface(64, 64, colorType)
                guard let image = unsafe composited.first else { break }
                _ = unsafe FramePlanRenderer.present(image, source: source, onto: target)
                unsafe surfaces.append(target)
            }
        }
        // The final pass onto every scanout color type: one program, whose
        // pipeline follows its target and the composition's format.
        // Its tables go with this recording, before any frame counts its own.
        let storage = ImageStorage(limits: .init(deviceBytes: 0))
        if let pass = unsafe FinalPass(recorder: recorder, storage: storage),
            let image = unsafe composited.first
        {
            for (index, colorType) in [
                nucleus.skia.ScanoutColorType.bgra8, .rgba8, .bgra1010102, .rgba1010102, .rgbaF16,
            ].enumerated() {
                let target = unsafe recorder.makeOffscreenSurface(64, 64, colorType)
                _ = unsafe pass.draw(
                    image, onto: target, outputID: UInt64(index),
                    pipeline: OutputColorPipeline(color: .sRGBDefault, targetBits: 8))
                unsafe surfaces.append(target)
            }
        }
        _ = unsafe recorder.snapRecording()
        unsafe withExtendedLifetime(surfaces) {}

        // Shrunk client content. The averaging shader samples its image many
        // times, so Graphite keys it by each step of the conversion, one fewer
        // from linear light, and by whether the buffer has an alpha channel.
        let shrunk = shrunkOps()
        let linear = SurfaceColorSpace.parametric(
            primaries: .bt2020, transfer: .curve(.linear)
        ).skiaColorSpace()
        var shrinking = unsafe images + tagged
        if let linear, let image = unsafe images.last {
            unsafe shrinking.append(image.withColorSpace(linear))
        }
        for unsafe image in unsafe shrinking {
            let accumulator = unsafe recorder.makeOffscreenSurface(width, height, range)
            let noAlpha = unsafe recorder.makeOffscreenSurface(width, height, range)
            guard unsafe accumulator.isValid(), unsafe noAlpha.isValid() else { return }
            let opaque = unsafe image.withAlpha(.ignored)
            _ = unsafe FramePlanRenderer.composite(
                ops: shrunk, onto: accumulator, resolveTexture: { _ in unsafe image },
                resolveShadow: { _ in nil })
            _ = unsafe FramePlanRenderer.composite(
                ops: shrunk, onto: noAlpha, resolveTexture: { _ in unsafe opaque },
                resolveShadow: { _ in nil })
            _ = unsafe recorder.snapRecording()
            unsafe withExtendedLifetime((accumulator, noAlpha)) {}
        }
    }

    /// A declared color space for the conversion every SDR client surface
    /// not in sRGB needs: a parametric curve, whatever its primaries, as the
    /// compositor's preferred description gives the shell and applications.
    /// Each transfer kind costs some eighty pipelines of Graphite's 512, so
    /// the HDR ones (PQ and HLG) compile on an HDR surface's first frame,
    /// into the device's on-disk pipeline cache, instead of in every
    /// process's warm-up.
    private static let taggedColorSpaces: [SurfaceColorSpace] = [
        .parametric(primaries: .displayP3, transfer: .curve(.power(2.2)))
    ]

    /// Blur sigmas spanning every kernel Graphite's blur picks, and its
    /// downsampled passes.
    private static let blurSigmas: [Float] = [1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64]

    /// Shadow caches drawn by the shadow producer at every blur size; returns
    /// them for the composite ops to sample.
    private static func shadowImages(
        recorder: nucleus.skia.Recorder, range: nucleus.skia.SurfaceRange,
        surfaces: inout [nucleus.skia.Surface]
    ) -> [nucleus.skia.Image] {
        var images: [nucleus.skia.Image] = unsafe []
        for sigma in blurSigmas {
            let surface = unsafe recorder.makeOffscreenSurface(96, 96, range)
            guard unsafe surface.isValid() else { continue }
            unsafe PaintProducer.draw(
                ShadowKey(
                    ShadowMaterial(
                        layerId: 0, rasterWidth: 96, rasterHeight: 96,
                        shapeRect: PlanRect(x: 16, y: 16, w: 64, h: 64),
                        cornerRadii: (10, 10, 10, 10), blurSigma: sigma, color: (0, 0, 0, 0.4))),
                on: surface.getCanvas())
            unsafe images.append(surface.imageView())
            unsafe surfaces.append(surface)
        }
        return unsafe images
    }

    /// Masks inside, equal to, around, and crossing the content: Graphite
    /// draws the rounded rect itself, drops the clip, or clips analytically.
    private static let masks: [RRectMask?] = [
        nil,
        RRectMask(rect: PlanRect(x: 12, y: 12, w: 40, h: 40), radii: (10, 10, 10, 10)),
        RRectMask(rect: PlanRect(x: 8, y: 8, w: 48, h: 48), radii: (10, 10, 10, 10)),
        RRectMask(rect: PlanRect(x: 4, y: 4, w: 56, h: 56), radii: (10, 10, 10, 10)),
        RRectMask(rect: PlanRect(x: 2, y: 2, w: 48, h: 48), radii: (10, 10, 10, 10)),
        RRectMask(rect: PlanRect(x: 14, y: 2, w: 36, h: 60), radii: (10, 10, 10, 10)),
    ]

    /// Content at whole and at fractional positions.
    private static let destinations = [
        PlanRect(x: 8, y: 8, w: 48, h: 48), PlanRect(x: 8.5, y: 8.25, w: 47.5, h: 47.3),
    ]

    /// Client content smaller than its 32 × 32 image, which a shader of its
    /// own averages: the content's shapes at half their size, one per cell.
    private static func shrunkOps() -> [PlanOp] {
        func half(_ rect: PlanRect) -> PlanRect {
            PlanRect(x: rect.x / 2, y: rect.y / 2, w: rect.w / 2, h: rect.h / 2)
        }
        var ops: [PlanOp] = []
        for mask in masks {
            for dst in destinations {
                for alpha: Float in [1, 0.5] {
                    let at = origin(ops.count)
                    ops.append(
                        .textureQuad(
                            TextureQuad(
                                role: .content, texture: PlanTextureHandle(raw: 1),
                                dst: placed(half(dst), at), src: nil, alpha: alpha,
                                maskRRect: mask.map {
                                    RRectMask(
                                        rect: placed(half($0.rect), at), radii: (5, 5, 5, 5))
                                })))
                }
            }
        }
        return ops
    }

    /// Every composite op shape the frame plan produces, one per cell.
    private static func compositeOps() -> [PlanOp] {
        let handle = PlanTextureHandle(raw: 1)
        var ops: [PlanOp] = []
        func next() -> (x: Float, y: Float) { origin(ops.count) }
        for mask in masks {
            for dst in destinations {
                for blendMode in [BlendMode.srcOver, .src] {
                    for alpha: Float in [1, 0.5] {
                        var at = next()
                        ops.append(
                            .fillQuad(
                                FillQuad(
                                    dst: placed(dst, at), color: (0.2, 0.4, 0.6, alpha),
                                    blendMode: blendMode,
                                    maskRRect: mask.map {
                                        RRectMask(rect: placed($0.rect, at), radii: $0.radii)
                                    })))
                        // Frames draw every texture over what is there, which
                        // Skia makes a replacement where the image is opaque
                        // and nothing fades or rounds it.
                        guard blendMode == .srcOver || (alpha == 1 && mask == nil) else {
                            continue
                        }
                        for src in [nil, PlanRect(x: 2, y: 2, w: 20, h: 20)] {
                            at = next()
                            ops.append(
                                .textureQuad(
                                    TextureQuad(
                                        role: .content, texture: handle, dst: placed(dst, at),
                                        src: src, alpha: alpha, blendMode: blendMode,
                                        maskRRect: mask.map {
                                            RRectMask(rect: placed($0.rect, at), radii: $0.radii)
                                        })))
                        }
                    }
                }
            }
        }
        for alpha: Float in [1, 0.5] {
            ops.append(
                .shadowQuad(
                    ShadowQuad(
                        texture: handle, dst: placed(PlanRect(x: 0, y: 0, w: 64, h: 64), next()),
                        src: PlanRect(x: 0, y: 0, w: 96, h: 96), alpha: alpha)))
            for borders: Float4 in [(0, 0, 0, 0), (1, 1, 1, 1), (2, 1, 3, 1)] {
                for radii: Float4 in [(0, 0, 0, 0), (10, 10, 10, 10)] {
                    ops.append(
                        .visualStyle(
                            VisualStyleQuad(
                                dst: placed(PlanRect(x: 8, y: 8, w: 48, h: 48), next()),
                                backgroundColor: (0.1, 0.1, 0.1, 0.8), borderWidths: borders,
                                borderTopColor: (1, 1, 1, 0.3),
                                borderRightColor: (1, 1, 1, 0.3),
                                borderBottomColor: (0, 0, 0, 0.3),
                                borderLeftColor: (1, 1, 1, 0.3),
                                cornerRadii: radii, alpha: alpha)))
                }
            }
        }
        return ops
    }

    /// The backdrop at every blur size, over each shape, tinted and not, opaque
    /// and faded, from cell `firstCell` on.
    private static func backdropOps(firstCell: Int) -> [PlanOp] {
        var ops: [PlanOp] = []
        for sigma in blurSigmas {
            for rounded in [false, true] {
                for (tintBlend, alpha): (Float, Float) in [(0, 1), (0.5, 1), (0.5, 0.75)] {
                    let at = origin(firstCell + ops.count)
                    let region = placed(PlanRect(x: 4, y: 4, w: 56, h: 56), at)
                    let rect: Float4 = (region.x, region.y, region.w, region.h)
                    ops.append(
                        .backdrop(
                            ExecSpec(
                                layerId: 1, groupId: 1, region: region,
                                shape: rounded
                                    ? .rrect(rect: rect, radii: (12, 12, 12, 12)) : .rect(rect),
                                mask: .none, tintRgba: (0.9, 0.9, 0.9, 1),
                                tintBlend: tintBlend, alpha: alpha, materialSigma: sigma)))
                }
            }
        }
        return ops
    }

    /// The joinable warm-up thread. Darwin spells `pthread_t` as a pointer,
    /// Glibc/Bionic as an integer and Windows has its own threads; the
    /// handle is only ever joined.
    @safe private struct WorkerThread {
        #if os(Windows)
        private let handle: HANDLE
        #else
        private let handle: pthread_t
        #endif

        /// Start a worker running the `State` retained at `retainedState`,
        /// taking over that retain. Returns nil, leaving the retain with the
        /// caller, when no thread starts.
        static func start(retainedState: UnsafeMutableRawPointer) -> WorkerThread? {
            #if os(Windows)
            guard
                let thread = unsafe CreateThread(
                    nil, 0,
                    { pointer in
                        unsafe PipelineWarmup.WorkerThread.run(retainedState: pointer)
                        return 0
                    }, retainedState, 0, nil)
            else { return nil }
            return unsafe WorkerThread(handle: thread)
            #elseif canImport(Darwin)
            var thread: pthread_t?
            let created = unsafe pthread_create(
                &thread, nil,
                { pointer in
                    unsafe PipelineWarmup.WorkerThread.run(retainedState: pointer)
                    return nil
                }, unsafe retainedState)
            guard created == 0, let thread = unsafe thread else { return nil }
            return unsafe WorkerThread(handle: thread)
            #else
            var thread = pthread_t()
            let created = unsafe pthread_create(
                &thread, nil,
                { pointer in
                    unsafe PipelineWarmup.WorkerThread.run(retainedState: pointer)
                    return nil
                }, unsafe retainedState)
            guard created == 0 else { return nil }
            return WorkerThread(handle: thread)
            #endif
        }

        private static func run(retainedState pointer: UnsafeMutableRawPointer?) {
            let state = unsafe Unmanaged<State>.fromOpaque(pointer!).takeRetainedValue()
            state.run()
        }

        func join() {
            #if os(Windows)
            let result = unsafe WaitForSingleObject(handle, INFINITE)
            precondition(result == WAIT_OBJECT_0)
            unsafe CloseHandle(handle)
            #elseif canImport(Darwin)
            unsafe pthread_join(handle, nil)
            #else
            pthread_join(handle, nil)
            #endif
        }
    }
}
