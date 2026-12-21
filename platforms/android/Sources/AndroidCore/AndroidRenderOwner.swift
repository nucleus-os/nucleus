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
    let cache: String?
    let publication: ScenePublication
    let reference: Bool

    init(_ surface: SurfaceBinding, cache: String?, reference: Bool) {
        unsafe window = surface.window!
        unsafe nucleus_android_window_acquire(window)
        width = surface.width
        height = surface.height
        self.cache = cache
        self.reference = reference
        var tree = LayerTree()
        if reference {
            var transaction = Transaction(contextId: compositorContextId)
            transaction.created = [
                LayerCreated(
                    nodeId: 1, kind: .container,
                    anchorPoint: Point2D(x: 0, y: 0),
                    bounds: Bounds(w: Float(width), h: Float(height)),
                    visualStyle: VisualStyle(backgroundColor: .init(0, 1, 0, 1)))
            ]
            transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
            guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
                preconditionFailure("Invalid Android reference scene")
            }
        }
        var source = RenderPublication()
        publication = ScenePublication(scene: source.publish(&tree, revision: 1), elapsedNs: 0)
    }

    deinit { unsafe nucleus_android_window_release(window) }
}

private struct FrameRequest: Sendable {
    let id: UInt64
    let generation: Int64
    let target: FrameTarget
    let lease: WindowLease
    let probe: Bool
}

struct AndroidRenderReport: Sendable {
    var attempts: UInt64 = 0
    var posts: UInt64 = 0
    var failures: UInt64 = 0
    var status: RenderStatus = .none
    var width: Int32 = 0
    var height: Int32 = 0
    var target: FrameTarget?
    var uiTarget: FrameTarget?
    var matched: Bool { target != nil && target == uiTarget }
}

/// One replaceable configuration and one cumulative reply. No lock spans
/// a device call, callback, or window release.
package final class AndroidRenderChannel: Sendable {
    private struct State: Sendable {
        var generation: Int64 = 0
        var lease: WindowLease?
        var report = AndroidRenderReport()
        var reference = false
        var interruptFirstSubmission = false
        var notifyUI: AndroidRenderWakeSink?
        var barrier: AndroidRenderWakeSink?
        var recordingChecked = false
    }
    private let state = Lock(State())
    fileprivate let uiThread = nucleus_android_current_thread_id()
    package var generation: Int64 { state.withLock { $0.lease == nil ? 0 : $0.generation } }
    var report: AndroidRenderReport { state.withLock { $0.report } }

    package func selectReferenceScene() -> Int32 {
        let notify = AndroidRenderWakeSink()
        return state.withLock {
            guard $0.lease == nil, !$0.reference else { return -1 }
            $0.reference = true
            $0.interruptFirstSubmission = true
            $0.notifyUI = notify
            return notify.descriptor
        }
    }

    // Only the smoke scene installs these holds. The UI never waits. Give
    // each hold its own descriptor so a late signal cannot release the next.
    fileprivate func holdReferenceFrame(_ generation: Int64, submitted: Bool) {
        let barrier = AndroidRenderWakeSink()
        let notify = state.withLock { state -> AndroidRenderWakeSink? in
            guard state.generation == generation, state.interruptFirstSubmission,
                submitted || !state.recordingChecked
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

    func install(_ surface: SurfaceBinding, cache: String?) {
        guard unsafe surface.window != nil, surface.width > 0, surface.height > 0 else {
            revoke()
            state.withLock { $0.report.status = .no_surface }
            return
        }
        let lease = WindowLease(surface, cache: cache, reference: state.withLock { $0.reference })
        replace(lease)
    }

    func delivered(_ target: FrameTarget) {
        state.withLock { $0.report.uiTarget = target }
    }

    func revoke() { replace(nil) }

    private func replace(_ lease: WindowLease?) {
        precondition(nucleus_android_current_thread_id() == uiThread)
        let (previous, barrier) = state.withLock {
            let old = $0.lease
            let held = $0.barrier
            $0.barrier = nil
            $0.recordingChecked = false
            $0.generation += 1
            $0.lease = lease
            if lease != nil { $0.report.status = .none }
            $0.report.target = nil
            $0.report.uiTarget = nil
            return (old, held)
        }
        barrier?.signalRenderWork()
        withExtendedLifetime(previous) {}
    }

    fileprivate func request(_ generation: Int64, target: FrameTarget) -> FrameRequest? {
        state.withLock {
            guard generation == $0.generation, let lease = $0.lease else { return nil }
            return FrameRequest(
                id: $0.report.attempts + 1, generation: generation,
                target: target, lease: lease, probe: $0.interruptFirstSubmission)
        }
    }

    fileprivate func finish(
        _ request: FrameRequest, _ outcome: OutputRenderOutcome,
        width: Int32, height: Int32, status: RenderStatus
    ) {
        state.withLock {
            guard $0.generation == request.generation, $0.lease === request.lease else { return }
            precondition(request.id == $0.report.attempts + 1)
            $0.report.attempts = request.id
            $0.report.target = request.target
            $0.report.width = width
            $0.report.height = height
            switch outcome {
            case .submitted:
                $0.report.posts += 1
                $0.report.status = .posted
            case .unchanged, .blocked: $0.report.status = .none
            case .failed, .rejected, .offered:
                $0.report.failures += 1
                $0.report.status = status == .none ? .render_failed : status
            }
        }
    }
}

/// One serial render looper, with a bounded retry after a device failure.
package final class AndroidRenderOwner {
    private let thread = nucleus_android_current_thread_id()
    private let channel: AndroidRenderChannel
    private let generation: Int64
    private let wake = AndroidRenderWakeSink()
    private let resources = SwiftResourceHost()
    private var engine: AndroidRenderEngine?
    private var retry = true
    package var wakeDescriptor: Int32 { wake.descriptor }

    package init?(channel: AndroidRenderChannel, generation: Int64) {
        precondition(thread != channel.uiThread)
        guard generation != 0, generation == channel.generation else { return nil }
        self.channel = channel
        self.generation = generation
    }

    deinit {
        precondition(thread == nucleus_android_current_thread_id())
        engine = nil
        resources.invalidate()
    }

    package func tick(_ presentation: Int64, _ deadline: Int64, _ interval: Int64) -> Bool {
        precondition(thread == nucleus_android_current_thread_id())
        let target = FrameTarget(
            presentationNanoseconds: UInt64(clamping: presentation),
            deadlineNanoseconds: UInt64(clamping: deadline),
            refreshIntervalNanoseconds: interval > 0 ? UInt64(interval) : nil)
        guard let request = channel.request(generation, target: target) else { return false }
        _ = wake.consume()
        let lease = request.lease
        if engine == nil {
            engine = unsafe AndroidRenderEngine(
                window: lease.window, cacheDirectory: lease.cache,
                reference: lease.reference,
                resourceHost: resources, asyncRenderWakeSink: wake)
        }
        if request.probe { channel.holdReferenceFrame(generation, submitted: false) }
        let result =
            engine?.frame(
                width: lease.width, height: lease.height,
                generation: UInt64(generation), target: target.presentationNanoseconds,
                publication: lease.publication,
                current: { [channel, generation] in channel.generation == generation },
                acceptSubmission: { [channel, generation, probe = request.probe] in
                    if probe { channel.holdReferenceFrame(generation, submitted: true) }
                    return channel.acceptSubmission(generation)
                })
            ?? .failed(.unavailable)
        channel.finish(
            request, result, width: engine?.lastExtentWidth ?? 0,
            height: engine?.lastExtentHeight ?? 0, status: engine?.lastStatus ?? .invalid_surface)
        guard generation == channel.generation else { return false }
        switch result {
        case .blocked: return true
        case .unchanged, .submitted:
            retry = true
            return wake.isPending
        case .failed, .rejected, .offered:
            engine = nil
            defer { retry = false }
            return retry
        }
    }
}
