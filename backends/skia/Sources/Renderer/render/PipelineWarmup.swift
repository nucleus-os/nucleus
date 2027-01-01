import BitmeadowDiagnostics
internal import RenderModel
internal import BitmeadowGraphics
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

/// Compiles, on a worker thread, the GPU pipelines that frames are drawn with,
/// so no frame waits on a compile: the composer's own, then Graphite's for what
/// paintings draw.
///
/// For Graphite's, the worker draws a catalog of paint commands as paintings are
/// drawn, on a recorder of its own, and snaps it without submitting it: Graphite
/// compiles a recording's pipelines when it snaps, into the context's shared
/// cache. A common draw that paintings gain gets a catalog entry in the same
/// change. A painting that still compiles a pipeline logs its label.
@safe final class PipelineWarmup {
    private let state: State
    private var thread: WorkerThread?

    /// Start warming the pipelines of `composer`, then `context`'s cache. Call
    /// on the context's thread.
    init?(
        context: bitmeadow.skia.GraphiteContext, after composer: (@Sendable () -> Int)? = nil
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
        let context: bitmeadow.skia.GraphiteContext
        let recorder: bitmeadow.skia.Recorder
        let composer: (@Sendable () -> Int)?
        let cancelled = Atomic(false)

        init(
            context: bitmeadow.skia.GraphiteContext, recorder: bitmeadow.skia.Recorder,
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
            for range in [bitmeadow.skia.SurfaceRange.standard, .extended] {
                guard !cancelled.load(ordering: .relaxed) else { return }
                unsafe PipelineWarmup.warmPaintings(range: range, recorder: recorder)
            }
            log("painting", unsafe context.warmedPipelineCount(), clock.now - started)
        }

        private func log(_ name: String, _ count: some BinaryInteger, _ elapsed: Duration) {
            BitmeadowLogger(subsystem: "renderer").info(
                "\(name) warm-up compiled \(count) pipelines in \(Int(elapsed / .milliseconds(1))) ms"
            )
        }
    }

    // MARK: The catalog

    /// Draw the catalog into paintings that hold `range`'s colors, and then
    /// what repairs one. A painting with a curve in it is multisampled, which
    /// gives each of its draws another pipeline than one without has.
    private static func warmPaintings(
        range: bitmeadow.skia.SurfaceRange, recorder: bitmeadow.skia.Recorder
    ) {
        // Every surface drawn into, kept until the snap: one released before it
        // drops its draws.
        var surfaces: [bitmeadow.skia.Surface] = unsafe []
        defer {
            _ = unsafe recorder.snapRecording()
            unsafe withExtendedLifetime(surfaces) {}
        }
        func makeSurface(
            _ width: Int32, _ height: Int32, _ range: bitmeadow.skia.SurfaceRange
        ) -> bitmeadow.skia.Surface? {
            let surface = unsafe recorder.makeOffscreenSurface(width, height, range)
            guard unsafe surface.isValid() else { return nil }
            unsafe surfaces.append(surface)
            return unsafe surface
        }

        // Pictures are held in either range, whatever the painting holds.
        var pictures: [UInt64: bitmeadow.skia.Image] = unsafe [:]
        for (handle, held) in [(UInt64(1), bitmeadow.skia.SurfaceRange.standard), (2, .extended)] {
            guard let picture = unsafe makeSurface(32, 32, held) else { return }
            unsafe picture.getCanvas().clear(bitmeadow.skia.Color(r: 0.5, g: 0, b: 0, a: 1))
            unsafe pictures[handle] = unsafe picture.imageView()
        }

        for hasCurves in [true, false] {
            let catalog = Catalog(pictures: [1, 2], hasCurves: hasCurves)
            guard let painting = unsafe makeSurface(catalog.width, catalog.height, range) else {
                return
            }
            let canvas = unsafe painting.getCanvas()
            unsafe canvas.clear(bitmeadow.skia.Color(r: 0, g: 0, b: 0, a: 0))
            unsafe PaintRasterizer.draw(
                commands: catalog.commands, payload: catalog.payload, onto: canvas, scaleX: 1,
                scaleY: 1, resolveImage: { unsafe pictures[$0] }, resolveEffect: { _ in nil })
            for (cell, alpha) in zip(catalog.textCells, [Float(1), 0.5]) {
                unsafe canvas.drawTextSample(
                    bitmeadow.skia.RectF(x: cell.x + 4, y: cell.y + 4, width: 56, height: 20),
                    bitmeadow.skia.Color(r: 1, g: 1, b: 1, a: 1), alpha)
            }
        }

        guard let repaired = unsafe makeSurface(64, 64, range), let held = unsafe pictures[1]
        else { return }
        unsafe PaintProducer.repaint(
            repaired.getCanvas(),
            over: (SampledImage(held), PlanRect(x: 8, y: 8, w: 48, h: 48)),
            width: 64, height: 64
        ) { _, _ in }
    }

    /// What paintings commonly draw. Each draw has a cell of its own, so none
    /// covers another and Graphite culls none of them.
    ///
    /// Blends other than source-over, blurs, effects and pictures with a gain
    /// map are left out. The first painting that draws one compiles its pipeline
    /// into the cache that the device keeps between launches.
    private struct Catalog {
        private static let cell: Float = 64
        private static let columns = 16

        private(set) var commands: [PaintCommand] = []
        private(set) var payload: [UInt8] = []
        /// Where text is drawn, opaque and faded.
        private(set) var textCells: [(x: Float, y: Float)] = []
        private var cells = 0

        var width: Int32 { Int32(Self.cell) * Int32(Self.columns) }
        var height: Int32 {
            Int32(Self.cell) * Int32((cells + Self.columns - 1) / Self.columns)
        }

        /// Without `hasCurves`, only what Graphite draws with one sample to a
        /// pixel.
        init(pictures: [UInt64], hasCurves: Bool) {
            for alpha: Float in [1, 0.5] {
                addShape(.rect, isStroked: false, isAligned: true, alpha: alpha)
                for isStroked in [false, true] {
                    addShape(.rect, isStroked: isStroked, alpha: alpha)
                    addShape(.roundedRect, isStroked: isStroked, alpha: alpha)
                    if hasCurves { addPath(Self.leaf, isStroked: isStroked, alpha: alpha) }
                }
                for outline in hasCurves ? [Self.box, Self.leaf] : [Self.box] {
                    addPath(
                        outline, shading: .linearGradient, scalars: [8, 8, 56, 56, 0, 1],
                        alpha: alpha)
                    addPath(
                        outline, shading: .radialGradient, scalars: [32, 32, 24, 0, 1],
                        alpha: alpha)
                    addPath(
                        outline, shading: .sweepGradient, scalars: [32, 32, 0, 360, 0, 1],
                        alpha: alpha)
                }
                for picture in pictures {
                    // Enlarged and shrunk, at whole and at fractional positions.
                    addPicture(picture, x: 8, y: 8, side: 48, alpha: alpha)
                    addPicture(picture, x: 8.5, y: 8.25, side: 47.4, alpha: alpha)
                    addPicture(picture, x: 8, y: 8, side: 16, alpha: alpha)
                    addPicture(picture, x: 8, y: 8, side: 16, alpha: alpha, isTinted: true)
                }
            }
            textCells = [next(), next()]
            guard hasCurves else { return }
            // Inside a rounded clip, as an avatar or a card's content is.
            addClipped { $0.addShape(.rect, isStroked: false, alpha: 1, in: $1) }
            for picture in pictures {
                addClipped { $0.addPicture(picture, x: 8, y: 8, side: 48, alpha: 1, in: $1) }
            }
        }

        private mutating func next() -> (x: Float, y: Float) {
            defer { cells += 1 }
            return (
                Float(cells % Self.columns) * Self.cell, Float(cells / Self.columns) * Self.cell
            )
        }

        private mutating func addShape(
            _ kind: PaintCommandKind, isStroked: Bool, isAligned: Bool = false, alpha: Float,
            in cell: (x: Float, y: Float)? = nil
        ) {
            let at = cell ?? next()
            // One on whole pixels has no edges to smooth.
            let area: (x: Float, y: Float, w: Float, h: Float) =
                isAligned ? (8, 8, 48, 48) : (8.5, 8.25, 47.5, 47.3)
            commands.append(
                PaintCommand(
                    kind: kind, x: at.x + area.x, y: at.y + area.y, w: area.w, h: area.h,
                    radius: 10, strokeWidth: isStroked ? 1.5 : 0, alpha: alpha,
                    color: Color(r: 0.2, g: 0.4, b: 0.6, a: 1), stroke: isStroked))
        }

        private mutating func addPicture(
            _ picture: UInt64, x: Float, y: Float, side: Float, alpha: Float,
            isTinted: Bool = false, in cell: (x: Float, y: Float)? = nil
        ) {
            let at = cell ?? next()
            commands.append(
                PaintCommand(
                    kind: .image, x: at.x + x, y: at.y + y, w: side, h: side, alpha: alpha,
                    imageHandle: picture, tintsImage: isTinted))
        }

        private typealias Outline = (verbs: [PaintPathVerb], points: [Float])

        /// A rectangle, which Graphite draws without a mask.
        private static let box: Outline = (
            [.move, .line, .line, .line, .close], [8, 8, 56, 8, 56, 56, 8, 56]
        )
        /// A shape of curves, which it draws through one.
        private static let leaf: Outline = (
            [.move, .cubic, .quad, .close], [8, 32, 16, 0, 48, 0, 56, 32, 32, 72, 8, 32]
        )

        /// `scalars` begin with a gradient's place in the cell.
        private mutating func addPath(
            _ outline: Outline, isStroked: Bool = false, shading: PaintShading = .color,
            scalars: [Float] = [], alpha: Float
        ) {
            let at = next()
            // Only a linear gradient has a second point to move.
            let moved = shading == .color ? 0 : shading == .linearGradient ? 4 : 2
            guard
                let slice = PaintPayload.append(
                    to: &payload, verbs: outline.verbs, points: Self.move(outline.points, to: at),
                    scalars: Self.move(Array(scalars.prefix(moved)), to: at)
                        + scalars.dropFirst(moved),
                    colors: shading == .color
                        ? []
                        : [
                            Color(r: 0.2, g: 0.4, b: 0.6, a: 1),
                            Color(r: 0.8, g: 0.6, b: 0.4, a: 1),
                        ])
            else { return }
            commands.append(
                PaintCommand(
                    kind: .path, shading: shading, strokeWidth: isStroked ? 1.5 : 0, alpha: alpha,
                    color: Color(r: 0.2, g: 0.4, b: 0.6, a: 1), payloadOffset: slice.offset,
                    payloadLength: slice.length, stroke: isStroked))
        }

        private static func move(_ points: [Float], to cell: (x: Float, y: Float)) -> [Float] {
            points.enumerated().map {
                $0.offset % 2 == 0 ? $0.element + cell.x : $0.element + cell.y
            }
        }

        private mutating func addClipped(
            _ add: (inout Self, (x: Float, y: Float)) -> Void
        ) {
            let at = next()
            let corner: Float = 10
            let (near, far) = (Float(12), Float(52))
            let points: [Float] = [
                near + corner, near, far - corner, near, far, near, far, near + corner,
                far, far - corner, far, far, far - corner, far, near + corner, far,
                near, far, near, far - corner, near, near + corner, near, near, near + corner, near,
            ]
            guard
                let slice = PaintPayload.append(
                    to: &payload,
                    verbs: [
                        .move, .line, .quad, .line, .quad, .line, .quad, .line, .quad, .close,
                    ], points: Self.move(points, to: at))
            else { return }
            commands.append(PaintCommand(kind: .save))
            commands.append(
                PaintCommand(
                    kind: .clipPath, payloadOffset: slice.offset, payloadLength: slice.length))
            add(&self, at)
            commands.append(PaintCommand(kind: .restore))
        }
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
