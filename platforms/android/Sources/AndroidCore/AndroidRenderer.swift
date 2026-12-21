internal import Android
internal import AndroidC
internal import NucleusUI
internal import NucleusPresentation
internal import NucleusRendering
internal import RenderModel
internal import AndroidPresentation
internal import NucleusSynchronization

/// Render-loop eventfd. A wake survives while the UI is busy.
final class AndroidRenderWakeSink: AsyncRenderWakeSink, Sendable {
    private let pending = Lock(false)
    /// The eventfd the host's looper watches. It lives as long as the sink.
    let descriptor: Int32

    init() {
        descriptor = eventfd(0, Int32(EFD_CLOEXEC | EFD_NONBLOCK))
        precondition(descriptor >= 0, "eventfd failed: errno \(errno)")
    }

    deinit {
        close(descriptor)
    }

    nonisolated func signalRenderWork() {
        pending.withLock { $0 = true }
        var one: UInt64 = 1
        _ = unsafe write(descriptor, &one, MemoryLayout<UInt64>.size)
    }

    var isPending: Bool { pending.withLock { $0 } }

    func consume() -> Bool {
        pending.withLock {
            let result = $0
            $0 = false
            return result
        }
    }
}

@safe struct SurfaceBinding {
    var window: UnsafeMutableRawPointer? = nil
    var width: Int32 = 0
    var height: Int32 = 0
    var format: Int32 = 0
    var generation: UInt64 = 0
}

struct AndroidRenderer {
    typealias Pixels = (Int32, Int32, Int32, Int32)
    private static let zero: Pixels = (0, 0, 0, 0)
    var edges = (zero, zero, zero)
    private var scale = 1.0
    var attached: Bool = false
    var started: Bool = false
    var surface_available_at_attach: Bool = false
    var asset_provider_available_at_attach: Bool = false
    /// Where the renderer keeps its pipeline cache between runs: the app's
    /// cache directory.
    private var cacheDirectory: String? = nil
    var surface: SurfaceBinding = SurfaceBinding()
    var attach_count: UInt64 = 0
    var start_count: UInt64 = 0
    var frame_count: UInt64 = 0
    var stop_count: UInt64 = 0
    var detach_count: UInt64 = 0
    var last_frame_time_nanos: Int64 = 0
    var drained_event_count: UInt64 = 0
    var last_event_hash: UInt32 = 2_166_136_261
    let channel = AndroidRenderChannel()
    private let scene = AndroidScene()
    var render_attempt_count: UInt64 { channel.report.attempts }
    var render_post_count: UInt64 { channel.report.posts }
    var render_failure_count: UInt64 { channel.report.failures }
    var last_render_status: RenderStatus { channel.report.status }
    var last_buffer_width: Int32 { channel.report.width }
    var last_buffer_height: Int32 { channel.report.height }
    var last_buffer_stride: Int32 { last_buffer_width }
    let last_buffer_format: Int32 = 0
    let last_lock_result: Int32 = 0
    let last_post_result: Int32 = 0

    @discardableResult
    mutating func attach(
        _ surface: SurfaceBinding, _ assetProviderAvailable: Bool, _ cacheDirectory: String?
    ) -> Bool {
        self.surface = surface
        self.cacheDirectory = cacheDirectory
        self.surface_available_at_attach = unsafe surface.window != nil
        self.asset_provider_available_at_attach = assetProviderAvailable
        self.attached = true
        self.started = false
        self.attach_count &+= 1
        return true
    }

    mutating func updateSurface(_ surface: SurfaceBinding) {
        self.surface = surface
        if started { installSurface() }
    }

    mutating func configureDensity(_ density: Float) {
        guard density.isFinite, density > 0, scale != Double(density) else { return }
        scale = Double(density)
        if started { installSurface() }
    }

    private func installSurface() {
        channel.install(surface, scale: scale, cache: cacheDirectory) { reference in
            if reference {
                MainActor.assumeIsolated { [scene, channel] in scene.start(channel) }
                return nil
            }
            var tree = LayerTree()
            var source = RenderPublication()
            return ScenePublication(
                scene: source.publish(&tree, revision: 1, presentationNs: nil), elapsedNs: 0)
        }
    }

    func receiveTouch(_ event: TouchEvent) {
        guard started && channel.usesReferenceScene && channel.generation != 0 else { return }
        MainActor.assumeIsolated { [scene] in scene.receiveTouch(event) }
    }

    private var active: Bool { started && channel.usesReferenceScene && channel.generation != 0 }

    // Only report matches for the two qualification inputs. Never log user text.
    var referenceInput: Int64 {
        guard active else { return 0 }
        return MainActor.assumeIsolated { [scene] in
            switch scene.application?.focusedTextField?.stringValue {
            case "trail": return 1
            case "trailx": return 2
            default: return 0
            }
        }
    }

    var referenceCompletions: UInt64 {
        guard active else { return 0 }
        return MainActor.assumeIsolated { [scene] in
            (scene.application?.content as? CapeGuide)?.skyCompletions ?? 0
        }
    }

    var editorID: Int64 {
        guard active else { return 0 }
        return MainActor.assumeIsolated { [scene] in scene.application?.editorID ?? 0 }
    }

    func editText(_ editor: Int64, _ text: String, _ composing: Bool) -> Bool {
        guard active else { return false }
        return MainActor.assumeIsolated { [scene] in
            scene.application?.editText(editor, text, composing) ?? false
        }
    }

    func key(
        _ action: Int32, _ code: Int32, _ repeats: Int32, _ meta: Int32, _ unicode: Int32,
        _ time: Int64
    ) {
        guard active else { return }
        MainActor.assumeIsolated { [scene] in
            scene.application?.key(action, code, repeats, meta, unicode, time)
        }
    }

    func close() {
        if channel.usesReferenceScene {
            MainActor.assumeIsolated { [scene] in scene.close() }
        }
    }

    mutating func start() -> Bool {
        if !attached { return false }
        started = true
        installSurface()
        start_count &+= 1
        return true
    }

    mutating func frame(_ target: FrameTarget, _ drainedEvents: DrainStats) -> Bool {
        if !started { return false }
        let generation = channel.delivered(target)
        if generation != 0 && channel.usesReferenceScene {
            let scale = self.scale
            func points(_ p: Pixels) -> EdgeInsets {
                EdgeInsets(
                    top: Double(p.0) / scale, left: Double(p.1) / scale,
                    bottom: Double(p.2) / scale, right: Double(p.3) / scale)
            }
            let insets = SceneInsets(
                systemBars: points(edges.0), displayCutout: points(edges.1),
                keyboard: points(edges.2))
            let width = surface.width
            let height = surface.height
            MainActor.assumeIsolated { [scene, channel] in
                if let publication = scene.frame(
                    target, generation: generation, width: width,
                    height: height, scale: scale, insets: insets, settled: channel.report.settled)
                {
                    let guide = scene.application?.content as? CapeGuide
                    precondition((scene.application?.liveSnapshots ?? 0) <= 4)
                    channel.publish(
                        publication, generation: generation,
                        transitioning: guide?.transitioning == true)
                }
            }
        }
        let frameTimeNanos = Int64(clamping: target.presentationNanoseconds)
        last_frame_time_nanos = frameTimeNanos
        drained_event_count &+= UInt64(drainedEvents.count)
        last_event_hash = drainedEvents.hash
        frame_count &+= 1
        return true
    }

    mutating func stop() -> Bool {
        if !attached { return false }
        started = false
        channel.revoke()
        stop_count &+= 1
        return true
    }

    @discardableResult
    mutating func detach() -> Bool {
        if !attached { return false }
        started = false
        attached = false
        surface = SurfaceBinding()
        channel.revoke()
        detach_count &+= 1
        return true
    }

    func renderStatusCode() -> Int32 {
        return last_render_status.rawValue
    }

    func smokeValue() -> Int32 {
        var hash: UInt32 = 2_166_136_261
        hash = nucMix(hash, attached ? 1 : 0)
        hash = nucMix(hash, started ? 1 : 0)
        hash = nucMix(hash, surface_available_at_attach ? 1 : 0)
        hash = nucMix(hash, asset_provider_available_at_attach ? 1 : 0)
        hash = nucMix(hash, UInt32(bitPattern: surface.width))
        hash = nucMix(hash, UInt32(bitPattern: surface.height))
        hash = nucMixU64(hash, surface.generation)
        hash = nucMixU64(hash, frame_count)
        hash = nucMixU64(hash, drained_event_count)
        hash = nucMix(hash, last_event_hash)
        hash = nucMixU64(hash, render_attempt_count)
        hash = nucMixU64(hash, render_post_count)
        hash = nucMixU64(hash, render_failure_count)
        hash = nucMix(hash, UInt32(bitPattern: last_render_status.rawValue))
        hash = nucMix(hash, UInt32(bitPattern: last_buffer_width))
        hash = nucMix(hash, UInt32(bitPattern: last_buffer_height))
        return Int32(hash & 0x7fff_ffff)
    }
}
