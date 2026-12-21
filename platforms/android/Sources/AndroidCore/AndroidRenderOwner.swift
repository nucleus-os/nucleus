internal import Android
internal import AndroidC
internal import AndroidPresentation
internal import NucleusPresentation
internal import NucleusRendering
internal import NucleusSynchronization
internal import RenderModel

/// ANativeWindow references may cross threads. Configuration is immutable.
/// The UI drops its reference immediately on replacement. A request keeps
/// the old one alive independently until the render owner releases it.
@safe private final class WindowLease: @unchecked Sendable {
    let window: UnsafeMutableRawPointer
    let width, height: Int32
    let scale: Double
    let cache: String?
    let wake = AndroidRenderWakeSink()
    let reference: Bool

    init(_ surface: SurfaceBinding, scale: Double, cache: String?, reference: Bool) {
        unsafe window = surface.window!
        unsafe nucleus_android_window_acquire(window)
        self.scale = scale
        width = surface.width
        height = surface.height
        self.cache = cache
        self.reference = reference
    }

    deinit { unsafe nucleus_android_window_release(window) }
}

fileprivate enum ReferenceHold: Int32, Sendable {
    case queued, submitted, presented
}

private enum ReferenceStall: Int32, Sendable {
    case none, ui, recording, retirement
}

private struct FrameRequest: Sendable {
    let id: UInt64
    let generation: Int64
    let target: FrameTarget
    let lease: WindowLease
    let publication: ScenePublication
    let stall: ReferenceStall
    let probe: Bool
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
    private struct State: Sendable {
        var generation: Int64 = 0
        var lease: WindowLease?
        var publication: ScenePublication?
        var report = AndroidRenderReport()
        var registration: AndroidRegistration?
        var reference: Bool { registration?.probe != nil }
        var validation = false
        var interruptFirstSubmission = false
        var notifyUI: AndroidRenderWakeSink?
        var barrier: AndroidRenderWakeSink?
        var recordingChecked = false
        var stall = ReferenceStall.none
        var claimed: UInt64 = 0
        var surfaceLoss: ReferenceHold?
    }
    let resources = SwiftResourceHost()
    deinit { resources.invalidate() }

    func requestFrame() {
        let wake = state.withLock { $0.lease?.wake }
        wake?.signalRenderWork()
    }

    private let state = Lock(State())
    fileprivate let uiThread = nucleus_android_current_thread_id()
    package var generation: Int64 { state.withLock { $0.lease == nil ? 0 : $0.generation } }
    package var postedGeneration: Int64 {
        state.withLock { $0.lease != nil && $0.report.submitted ? $0.generation : 0 }
    }

    var report: AndroidRenderReport { state.withLock { $0.report } }

    package func selectApplication(_ name: String, validation: Bool) -> Int32 {
        guard let registration = AndroidRegistration.lookup(name) else { return -1 }
        let notify = AndroidRenderWakeSink()
        return state.withLock {
            guard $0.generation == 0, $0.registration == nil else { return -1 }
            $0.registration = registration
            $0.validation = validation
            $0.interruptFirstSubmission = $0.reference
            $0.notifyUI = notify
            return notify.descriptor
        }
    }

    // Advance only the selected owner to its barrier. Choreographer and
    // lifecycle delivery stay live even when no recording can proceed.
    package func referenceStall(_ stage: Int32) -> Bool {
        precondition(nucleus_android_current_thread_id() == uiThread)
        guard let mode = ReferenceStall(rawValue: stage) else { return false }
        let wake = state.withLock { state -> AndroidRenderWakeSink? in
            guard state.reference, let lease = state.lease, !state.interruptFirstSubmission,
                state.surfaceLoss == nil, state.barrier == nil,
                (state.stall == .none) != (mode == .none)
            else { return nil }
            state.stall = mode
            state.report.frozen = false
            if mode == .none {
                state.report.recovery = state.report.published
            } else {
                state.report.heldRevision = 0
                state.report.replacements = 0
                state.report.samples = 0
                state.report.recovery = 0
                state.report.recovered = 0
            }
            return lease.wake
        }
        wake?.signalRenderWork()
        return wake != nil
    }

    package func armSurfaceLoss(_ stage: Int32) -> Bool {
        precondition(nucleus_android_current_thread_id() == uiThread)
        guard let hold = ReferenceHold(rawValue: stage) else { return false }
        return state.withLock {
            guard $0.reference, $0.lease != nil, !$0.interruptFirstSubmission, $0.stall == .none,
                $0.surfaceLoss == nil, $0.barrier == nil
            else { return false }
            $0.surfaceLoss = hold
            return true
        }
    }

    // Only the smoke scene installs these holds. The UI never waits. Give
    // each hold its own descriptor so a late signal cannot release the next.
    fileprivate func holdReferenceFrame(_ generation: Int64, at stage: ReferenceHold) {
        let barrier = AndroidRenderWakeSink()
        let notify = state.withLock { state -> AndroidRenderWakeSink? in
            guard state.generation == generation,
                state.surfaceLoss == stage
                    || (state.interruptFirstSubmission
                        && (stage == .submitted || (stage == .queued && !state.recordingChecked)))
            else { return nil }
            state.barrier = barrier
            state.recordingChecked = true
            return state.notifyUI
        }
        guard let notify else { return }
        notify.signalRenderWork()
        var descriptor = pollfd(fd: barrier.descriptor, events: Int16(POLLIN), revents: 0)
        var result: Int32
        repeat {
            result = unsafe poll(&descriptor, 1, 10_000)
        } while result < 0 && errno == EINTR
        precondition(result == 1 && barrier.isPending, "reference frame missed UI input")
    }

    package var referenceHeld: Bool { state.withLock { $0.barrier != nil } }

    package func releaseReferenceFrame() {
        precondition(nucleus_android_current_thread_id() == uiThread)
        let barrier = state.withLock { state in
            defer { state.barrier = nil }
            return state.barrier
        }
        barrier?.signalRenderWork()
    }

    // The qualification scene loses its first device after real GPU
    // submission. Exercise discard and recreation without a driver reset.
    fileprivate func acceptSubmission(_ generation: Int64) -> Bool {
        state.withLock {
            guard $0.generation == generation else { return false }
            if $0.interruptFirstSubmission {
                $0.interruptFirstSubmission = false
                return false
            }
            return true
        }
    }

    var registration: AndroidRegistration? { state.withLock { $0.registration } }
    fileprivate var validates: Bool { state.withLock { $0.validation } }

    func install(
        _ surface: SurfaceBinding, scale: Double, cache: String?,
        initial: (Bool) -> ScenePublication?
    ) {
        precondition(nucleus_android_current_thread_id() == uiThread)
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
        precondition(nucleus_android_current_thread_id() == uiThread)
        return state.withLock {
            $0.report.uiTarget = target
            if $0.report.target == target { $0.report.matched = true }
            return $0.lease == nil ? 0 : $0.generation
        }
    }

    func publish(_ publication: ScenePublication, generation: Int64, transitioning: Bool) {
        precondition(nucleus_android_current_thread_id() == uiThread)
        // Keep the displaced snapshot alive until the lock has been released.
        let displaced = state.withLock { state -> (ScenePublication?, AndroidRenderWakeSink)? in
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
            return (previous, lease.wake)
        }
        if let (previous, wake) = displaced {
            withExtendedLifetime(previous) { wake.signalRenderWork() }
        }
    }

    func revoke() { replace(nil, nil) }

    private func replace(_ lease: WindowLease?, _ publication: ScenePublication?) {
        precondition(nucleus_android_current_thread_id() == uiThread)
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
                target: target, lease: lease, publication: publication,
                stall: $0.stall, probe: $0.interruptFirstSubmission || $0.surfaceLoss != nil)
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
    private let thread = nucleus_android_current_thread_id()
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
        precondition(thread == nucleus_android_current_thread_id())
        AndroidRenderEngine.retire(&engine)
    }

    package func tick(_ presentation: Int64, _ deadline: Int64, _ interval: Int64) -> Bool {
        precondition(thread == nucleus_android_current_thread_id())
        let target = FrameTarget(
            presentationNanoseconds: UInt64(clamping: presentation),
            deadlineNanoseconds: UInt64(clamping: deadline),
            refreshIntervalNanoseconds: interval > 0 ? UInt64(interval) : nil)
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
                resourceHost: channel.resources, asyncRenderWakeSink: wake)
        }
        if request.probe { channel.holdReferenceFrame(generation, at: .queued) }
        let result =
            engine?.frame(
                width: lease.width, height: lease.height, scale: lease.scale,
                generation: UInt64(generation), target: target.presentationNanoseconds,
                publication: request.publication, holdRetirement: request.stall == .retirement,
                current: { [channel, generation] in channel.generation == generation },
                acceptSubmission: { [channel, generation, probe = request.probe] in
                    if probe { channel.holdReferenceFrame(generation, at: .submitted) }
                    return channel.acceptSubmission(generation)
                })
            ?? .failed(.unavailable)
        if request.probe, case .submitted = result {
            channel.holdReferenceFrame(generation, at: .presented)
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
        case .failed, .rejected, .offered:
            AndroidRenderEngine.retire(&engine)
            exhausted = !retry
            defer { retry = false }
            return retry
        }
    }
}
