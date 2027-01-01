internal import Android
internal import AndroidC
internal import AndroidPresentation
internal import BitmeadowPresentation
internal import BitmeadowRendering
internal import BitmeadowSynchronization
internal import RenderModel

/// ANativeWindow references may cross threads. Configuration is immutable.
/// The UI drops its reference immediately on replacement. A request keeps
/// the old one alive independently until the render owner releases it.
@safe final class WindowLease: @unchecked Sendable {
    let window: UnsafeMutableRawPointer
    let width, height: Int32
    let scale: Double
    let cache: String?
    let wake = AndroidRenderWakeSink()
    let reference: Bool

    init(_ surface: SurfaceBinding, scale: Double, cache: String?, reference: Bool) {
        unsafe window = surface.window!
        unsafe bitmeadow_android_window_acquire(window)
        self.scale = scale
        width = surface.width
        height = surface.height
        self.cache = cache
        self.reference = reference
    }

    deinit { unsafe bitmeadow_android_window_release(window) }
}

enum ReferenceHold: Int32, Sendable {
    case queued, submitted, presented
}

enum ReferenceStall: Int32, Sendable {
    case none, ui, recording, retirement
}

private struct FrameRequest: Sendable {
    let id: UInt64
    let generation: Int64
    let target: FrameTarget
    let lease: WindowLease
    let publication: ScenePublication
    let images: AndroidPublishedImages
    let stall: ReferenceStall
    let checkpoint: AndroidRenderChannel.Checkpoint?
}

struct AndroidRenderReport: Sendable {
    var published: UInt64 = 0
    var samples: UInt64 = 0
    var heldRevision: UInt64 = 0
    var heldSlots = 0
    var replacements: UInt64 = 0
    var frozen = false
    var recovery: UInt64 = 0
    var recovered: UInt64 = 0
    var settled: UInt64?
    var submitted = false
    var attempts: UInt64 = 0
    var posts: UInt64 = 0
    var failures: UInt64 = 0
    var status: RenderStatus = .none
    var width: Int32 = 0
    var height: Int32 = 0
    var target: FrameTarget?
    var uiTarget: FrameTarget?
    // Remember a real pair in this generation. During continuous animation
    // the UI may already have the next target when diagnostics sample us.
    var matched = false
}

/// One replaceable configuration and one cumulative reply. No lock spans
/// a device call, callback, or window release.
package final class AndroidRenderChannel: Sendable {
    typealias Checkpoint = @Sendable (AndroidRenderChannel, Int64, ReferenceHold) -> Bool

    struct State: Sendable {
        var generation: Int64 = 0
        var lease: WindowLease?
        var publication: ScenePublication?
        var report = AndroidRenderReport()
        var registration = AndroidRegistration.initial
        var checkpoint: Checkpoint?
        var reference: Bool { registration?.probe != nil }
        var validation = false
        var interruptFirstSubmission = false
        var notifyUI: AndroidRenderWakeSink?
        var barrier: AndroidRenderWakeSink?
        var recordingChecked = false
        var stall = ReferenceStall.none
        var claimed: UInt64 = 0
        var surfaceLoss: ReferenceHold?
        /// The system is short of memory, which the render owner has yet to
        /// hear.
        var isMemoryShort = false
    }
    let resources = SwiftResourceHost()
    let images = AndroidImageStore()
    deinit { resources.invalidate() }

    func requestFrame() {
        let wake = state.withLock { $0.lease?.wake }
        wake?.signalRenderWork()
    }

    /// Have the renderer let go of what it can draw again, before its next
    /// frame. Without a window there is no renderer.
    func relieveMemory() {
        let wake = state.withLock {
            $0.isMemoryShort = $0.lease != nil
            return $0.lease?.wake
        }
        wake?.signalRenderWork()
    }

    fileprivate func takeMemoryShortage() -> Bool {
        state.withLock { state in
            defer { state.isMemoryShort = false }
            return state.isMemoryShort
        }
    }

    let state = Lock(State())
    let uiThread = bitmeadow_android_current_thread_id()
    package var generation: Int64 { state.withLock { $0.lease == nil ? 0 : $0.generation } }
    package var postedGeneration: Int64 {
        state.withLock { $0.lease != nil && $0.report.submitted ? $0.generation : 0 }
    }

    var report: AndroidRenderReport { state.withLock { $0.report } }

    var registration: AndroidRegistration? { state.withLock { $0.registration } }
    fileprivate var validates: Bool { state.withLock { $0.validation } }

    func install(
        _ surface: SurfaceBinding, scale: Double, cache: String?,
        initial: (Bool) -> ScenePublication?
    ) {
        precondition(bitmeadow_android_current_thread_id() == uiThread)
        guard unsafe surface.window != nil, surface.width > 0, surface.height > 0 else {
            revoke()
            state.withLock { $0.report.status = .no_surface }
            return
        }
        let lease = WindowLease(
            surface, scale: scale, cache: cache, reference: registration?.probe != nil)
        replace(lease, initial(registration != nil))
    }

    func delivered(_ target: FrameTarget) -> Int64 {
        precondition(bitmeadow_android_current_thread_id() == uiThread)
        return state.withLock {
            $0.report.uiTarget = target
            if $0.report.target == target { $0.report.matched = true }
            return $0.lease == nil ? 0 : $0.generation
        }
    }

    func publish(_ publication: ScenePublication, generation: Int64, transitioning: Bool) {
        precondition(bitmeadow_android_current_thread_id() == uiThread)
        // Keep the displaced snapshot alive until the lock has been released.
        let displaced = state.withLock {
            state -> (ScenePublication?, AndroidDisplacedImages, AndroidRenderWakeSink)? in
            guard state.generation == generation, let lease = state.lease else { return nil }
            let previous = state.publication
            if let previous, previous.scene.revision >= publication.scene.revision { return nil }
            let revision = publication.scene.revision
            if state.stall != .none, state.report.heldRevision != 0,
                state.report.published > state.claimed
            {
                state.report.replacements += 1
            }
            if state.stall == .ui && transitioning {
                state.report.heldRevision = revision
                state.report.frozen = true
            }
            state.report.published = revision
            state.publication = publication
            return (previous, images.publish(), lease.wake)
        }
        if let (previous, replaced, wake) = displaced {
            withExtendedLifetime((previous, replaced)) { wake.signalRenderWork() }
        }
    }

    func revoke() { replace(nil, nil) }

    private func replace(_ lease: WindowLease?, _ publication: ScenePublication?) {
        precondition(bitmeadow_android_current_thread_id() == uiThread)
        let (previous, barrier) = state.withLock {
            let old = ($0.lease, $0.publication)
            let held = $0.barrier
            $0.barrier = nil
            $0.surfaceLoss = nil
            $0.recordingChecked = false
            $0.generation += 1
            $0.lease = lease
            $0.publication = publication
            $0.stall = .none
            $0.claimed = 0
            $0.report = AndroidRenderReport(
                attempts: $0.report.attempts, posts: $0.report.posts,
                failures: $0.report.failures, status: lease == nil ? $0.report.status : .none)
            return (old, held)
        }
        barrier?.signalRenderWork()
        withExtendedLifetime(previous) {}
    }

    fileprivate func wake(for generation: Int64) -> AndroidRenderWakeSink? {
        state.withLock { $0.generation == generation ? $0.lease?.wake : nil }
    }

    fileprivate func request(_ generation: Int64, target: FrameTarget) -> FrameRequest? {
        state.withLock {
            guard generation == $0.generation, let lease = $0.lease,
                let publication = $0.publication
            else { return nil }
            if ($0.stall != .recording || $0.report.heldRevision == 0) && $0.report.heldSlots < 2 {
                $0.claimed = publication.scene.revision
            }
            if $0.stall == .recording && $0.report.heldRevision == 0 {
                $0.report.heldRevision = $0.claimed
            }
            return FrameRequest(
                id: $0.report.attempts + 1, generation: generation,
                target: target, lease: lease, publication: publication, images: images.published,
                stall: $0.stall,
                checkpoint: $0.interruptFirstSubmission || $0.surfaceLoss != nil
                    ? $0.checkpoint : nil)
        }
    }

    fileprivate func finish(
        _ request: FrameRequest, _ outcome: OutputRenderOutcome,
        width: Int32, height: Int32, status: RenderStatus, sampled: Bool, slots: Int
    ) -> Bool {
        state.withLock {
            guard $0.generation == request.generation, $0.lease === request.lease else {
                return false
            }
            let previous = $0.report.settled
            $0.report.heldSlots = slots
            if request.stall == .retirement, slots > 0, $0.report.heldRevision == 0 {
                $0.report.heldRevision = request.publication.scene.revision
            }
            precondition(request.id == $0.report.attempts + 1)
            $0.report.attempts = request.id
            if $0.report.uiTarget == request.target { $0.report.matched = true }
            $0.report.target = request.target
            $0.report.width = width
            $0.report.height = height
            switch outcome {
            case .submitted:
                $0.report.submitted = width == request.lease.width && height == request.lease.height
                $0.report.settled = request.publication.scene.revision
                $0.report.posts += 1
                if sampled && $0.report.frozen
                    && $0.report.heldRevision == request.publication.scene.revision
                {
                    $0.report.samples += 1
                }
                if $0.report.recovery != 0
                    && request.publication.scene.revision >= $0.report.recovery
                {
                    $0.report.recovered = request.publication.scene.revision
                    $0.report.recovery = 0
                }
                $0.report.status = .posted
            case .unchanged:
                $0.report.settled = request.publication.scene.revision
                $0.report.status = .none
            case .blocked: $0.report.status = .none
            case .failed, .rejected, .offered:
                $0.report.failures += 1
                $0.report.status = status == .none ? .render_failed : status
            }
            // The UI target may have arrived before this reply. Deliver
            // one more target for a newly settled revision, even at idle.
            return previous != $0.report.settled && $0.registration != nil
        }
    }
}

/// One serial render looper, with a bounded retry after a device failure.
package final class AndroidRenderOwner {
    private let thread = bitmeadow_android_current_thread_id()
    private let channel: AndroidRenderChannel
    private let generation: Int64
    private let wake: AndroidRenderWakeSink
    private var engine: AndroidRenderEngine?
    private var retry = true

    // Let Android release its resize transaction after a matching queue post
    // or a terminal failure. The first failed attempt still has a retry.
    private var exhausted = false
    package var redrawFinished: Bool { exhausted || channel.postedGeneration == generation }
    private var paused: FrameRequest?
    package var wakeDescriptor: Int32 { wake.descriptor }

    package init?(channel: AndroidRenderChannel, generation: Int64) {
        precondition(thread != channel.uiThread)
        guard let wake = channel.wake(for: generation) else { return nil }
        self.wake = wake
        self.channel = channel
        self.generation = generation
    }

    deinit {
        precondition(thread == bitmeadow_android_current_thread_id())
        AndroidRenderEngine.retire(&engine)
    }

    package func tick(_ presentation: Int64, _ deadline: Int64, _ interval: Int64) -> Bool {
        precondition(thread == bitmeadow_android_current_thread_id())
        let target = FrameTarget(
            presentationNanoseconds: UInt64(clamping: presentation),
            deadlineNanoseconds: UInt64(clamping: deadline),
            refreshIntervalNanoseconds: interval > 0 ? UInt64(interval) : nil,
            hostSupplied: presentation > 0)
        guard let request = channel.request(generation, target: target) else { return false }
        _ = wake.consume()
        if request.stall == .recording {
            // Pin only the selected request. Its successors share the
            // channel's single replaceable publication until release.
            if paused == nil { paused = request }
            return true
        }
        paused = nil
        let lease = request.lease
        if engine == nil {
            engine = unsafe AndroidRenderEngine(
                window: lease.window, cacheDirectory: lease.cache,
                reference: lease.reference, validation: channel.validates,
                resourceHost: channel.resources, images: channel.images, asyncRenderWakeSink: wake)
        }
        if channel.takeMemoryShortage() { engine?.relieveMemory() }
        _ = request.checkpoint?(channel, generation, .queued)
        let result =
            engine?.frame(
                width: lease.width, height: lease.height, scale: lease.scale,
                generation: UInt64(generation), target: target.presentationNanoseconds,
                publication: request.publication, images: request.images,
                holdRetirement: request.stall == .retirement,
                current: { [channel, generation] in channel.generation == generation },
                acceptSubmission: { [channel, generation, checkpoint = request.checkpoint] in
                    checkpoint?(channel, generation, .submitted)
                        ?? (channel.generation == generation)
                })
            ?? .failed(.unavailable)
        if case .submitted = result {
            _ = request.checkpoint?(channel, generation, .presented)
        }
        let deliverSettlement = channel.finish(
            request, result, width: engine?.lastExtentWidth ?? 0,
            height: engine?.lastExtentHeight ?? 0, status: engine?.lastStatus ?? .invalid_surface,
            sampled: engine?.sampling == true, slots: engine?.heldSubmissions ?? 0)
        guard generation == channel.generation else { return false }
        switch result {
        case .blocked: return true
        case .unchanged, .submitted:
            exhausted = false
            retry = true
            return deliverSettlement || wake.isPending || engine?.sampling == true
                || engine?.lacksRoom == true
        case .failed, .rejected, .offered:
            AndroidRenderEngine.retire(&engine)
            exhausted = !retry
            defer { retry = false }
            return retry
        }
    }
}
