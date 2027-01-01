import Dispatch
import Metal
package import QuartzCore
import BitmeadowSynchronization
package import BitmeadowPresentation

#if os(macOS)
/// A finished frame of a window whose size is moving. Whoever moves the
/// window presents the frame on the main thread, in the same transaction.
package struct AppleTransitionFrame: @unchecked Sendable {
    /// The backing size the frame was drawn for.
    package let pixels: CGSize
    let target: FrameTarget
    let drawable: any CAMetalDrawable

    @MainActor package func present() { drawable.present() }
}

/// The render thread answers each layout of a moving window here: with its
/// frame, or that none follows. The main thread can wait for the answer to
/// one layout. A frame nobody waited for stays until it is taken or replaced.
final class AppleTransitionFrames: Sendable {
    private struct State: @unchecked Sendable {
        var frame: AppleTransitionFrame?
        var failed: FrameTarget?
    }
    private let state = Lock(State())
    private let answered = DispatchSemaphore(value: 0)

    func finish(_ frame: AppleTransitionFrame) {
        state.withLock { $0.frame = frame }
        answered.signal()
    }

    /// No frame follows the layout for `target`.
    func fail(_ target: FrameTarget) {
        state.withLock { $0.failed = target }
        answered.signal()
    }

    func take() -> AppleTransitionFrame? {
        state.withLock {
            defer { $0.frame = nil }
            return $0.frame
        }
    }

    /// The frame of the layout for `target`, or nil once it is known to have
    /// none or `deadline` passes. An older frame met on the way is let go.
    func wait(for target: FrameTarget, until deadline: DispatchTime) -> AppleTransitionFrame? {
        while true {
            let (frame, failed) = state.withLock { state in
                defer { state.frame = nil }
                return (state.frame, state.failed == target)
            }
            if let frame, frame.target == target { return frame }
            if failed { return nil }
            guard answered.wait(timeout: deadline) == .success else { return nil }
        }
    }
}
#endif

/// AppKit resolves points, backing pixels and screen identity together.
package struct AppleWindowGeometry: Equatable, Sendable {
    let size: CGSize
    let pixels: CGSize
    let scale: Double
    let maximumFPS: Int
    let displayID: UInt64?
    let refresh: WindowFrameProbe.Refresh

    package init(
        size: CGSize, backing: CGSize, scale: Double, maximumFPS: Int,
        displayID: UInt64? = nil, refresh: WindowFrameProbe.Refresh = .unknown
    ) {
        self.size = size
        self.pixels = CGSize(
            width: max(1, backing.width.rounded()), height: max(1, backing.height.rounded()))
        self.scale = scale
        self.maximumFPS = maximumFPS
        self.displayID = displayID
        self.refresh = refresh
    }
}

/// The UI owns layer configuration. Only the render thread attaches the
/// display link to this layer and consumes its update drawables.
struct AppleAttachment: @unchecked Sendable {
    let output: AppleOutput
    let layer: CAMetalLayer
    let generation: UInt64
    let geometry: AppleWindowGeometry
    let needsLayout: Bool
    let transitioning: Bool
    let visible: Bool
    let extended: Bool
}

/// A queued delivery holds one replaceable target. Revocation cancels it
/// immediately, even if the render thread is still inside recording.
package final class AppleTickGate: Sendable {
    /// The render thread and Metal's completion queue hand each stage to the
    /// observer. Nothing draws into a drawable that is retired but still held.
    package enum Stage: @unchecked Sendable {
        case linkCreated
        case tick
        case acquiring
        case checked(UInt64)
        case independent(UInt64)
        case recording
        case retirement(serial: UInt64, revision: UInt64, drawable: any CAMetalDrawable)
    }
    let observe: (@Sendable (Stage) -> Void)?
    private struct State: Sendable {
        var generation: UInt64 = 0
        var pending: FrameTarget?
        var scheduled = false
        var nextSerial: UInt64 = 0
        var outstanding: Set<UInt64> = []
        var completed: UInt64 = 0
        var failed: UInt64 = 0
        /// Earlier serials still occupy slots but cannot affect recovery.
        var revokedThrough: UInt64 = 0
        /// Whether the last retirement of this attachment failed.
        var failing = false
    }
    private let state = Lock(State())
    package init(observe: (@Sendable (Stage) -> Void)? = nil) {
        self.observe = observe
    }
    /// All attachments share two slots. A late completion removes only its
    /// own serial, even when the old link no longer exists.
    package var usage: (submitted: UInt64, completed: UInt64, failed: UInt64, outstanding: Int) {
        state.withLock { ($0.nextSerial, $0.completed, $0.failed, $0.outstanding.count) }
    }

    package func reserve(_ generation: UInt64) -> UInt64? {
        state.withLock {
            guard $0.generation == generation, $0.outstanding.count < 2 else { return nil }
            $0.nextSerial += 1
            $0.outstanding.insert($0.nextSerial)
            return $0.nextSerial
        }
    }

    /// Returns whether the window needs another frame in place of this one,
    /// which failed. Only the first of a row asks for it: a GPU that fails
    /// that one too waits for new content.
    @discardableResult
    package func retire(_ serial: UInt64, success: Bool) -> Bool {
        state.withLock {
            guard $0.outstanding.remove(serial) != nil else { return false }
            if success { $0.completed += 1 } else { $0.failed += 1 }
            guard serial > $0.revokedThrough else { return false }
            defer { $0.failing = !success }
            return !success && !$0.failing
        }
    }

    package func revoke() -> UInt64 {
        state.withLock {
            $0.generation += 1
            $0.revokedThrough = $0.nextSerial
            $0.failing = false
            $0.pending = nil
            return $0.generation
        }
    }
    package func accepts(_ generation: UInt64) -> Bool {
        state.withLock { $0.generation == generation }
    }
    package func offer(_ target: FrameTarget, generation: UInt64, requested: Bool) -> Bool {
        state.withLock {
            guard $0.generation == generation, requested || $0.pending != nil else { return false }
            $0.pending = target
            defer { $0.scheduled = true }
            return !$0.scheduled
        }
    }
    package func take() -> FrameTarget? {
        state.withLock {
            defer { $0.pending = nil; $0.scheduled = false }
            return $0.pending
        }
    }
}

@MainActor
final class AppleOutput: AppleWindowOutput {
    nonisolated let id: UInt64
    nonisolated let gate: AppleTickGate
    let services: AppleApplicationServices
    private var layer: CAMetalLayer
    private let executor: AppleRenderExecutor
    private var visible = false
    private var transitioning = false
    #if os(macOS)
    nonisolated let transitionFrames = AppleTransitionFrames()
    /// The moving window's last layout whose answer nobody has taken.
    private var unanswered: FrameTarget?
    var onTransitionFrame: (@MainActor () -> Void)?
    #endif
    private var generation: UInt64 = 0
    private var detached = false
    private var extended = false
    private var geometry: AppleWindowGeometry?
    private var needsLayout = false
    private var headroom: Float = 1
    private var awaitingPublication: FrameTarget?
    var onTick: (@MainActor (FrameTarget) -> Void)?

    init(
        id: UInt64, layer: CAMetalLayer, device: any MTLDevice, services: AppleApplicationServices,
        executor: AppleRenderExecutor, observe: (@Sendable (AppleTickGate.Stage) -> Void)?
    ) {
        gate = AppleTickGate(observe: observe)
        self.id = id
        self.layer = layer
        self.services = services
        self.executor = executor
        install(device)
    }

    private func install(_ device: any MTLDevice) {
        layer.device = device
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        applyRange()
    }

    func arm() {
        if visible && !detached { executor.send(.arm(id)) }
    }

    /// Keep the output's outstanding slots charged until their original
    /// completions arrive, even if the replacement has identical geometry.
    func replaceLayer(_ replacement: CAMetalLayer) {
        guard !detached, layer !== replacement, let device = layer.device else { return }
        layer = replacement
        install(device)
        needsLayout = onTick != nil
        configure()
    }

    #if os(macOS)
    nonisolated func retryLaunch(_ generation: UInt64) {
        executor.send(.retryLaunch(id, generation))
    }
    #endif

    func deliver() {
        guard let target = gate.take(), !detached, visible else { return }
        awaitingPublication = target
        onTick?(target)
    }

    #if os(macOS)
    func setTransitioning(_ active: Bool) {
        guard transitioning != active else { return }
        transitioning = active
        configure()
    }

    /// A stalled renderer holds the main thread this long for one frame.
    /// The frame then presents by itself when it arrives.
    private static let patience = DispatchTimeInterval.milliseconds(100)

    func layOutTransition() -> Bool {
        guard transitioning, visible, !detached else { return false }
        let before = unanswered
        deliver()
        return unanswered != before
    }

    func takeTransitionFrame(waiting: Bool) -> AppleTransitionFrame? {
        guard !detached, transitioning else {
            // The window came to rest. Its display link draws it from here,
            // and a late frame of the movement must not follow one of those.
            _ = transitionFrames.take()
            return nil
        }
        guard waiting, let target = unanswered else {
            let frame = transitionFrames.take()
            if frame?.target == unanswered { unanswered = nil }
            return frame
        }
        unanswered = nil
        return transitionFrames.wait(for: target, until: .now() + Self.patience)
    }

    /// The render thread finished a frame. Whoever waited for it already has it.
    nonisolated func transitionFrameFinished() {
        Task { @MainActor in
            if !detached { onTransitionFrame?() }
        }
    }
    #endif

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        // A hidden UI may have changed without publishing. Even at the
        // same size, wait for its own reply before displaying a revision.
        if visible && onTick != nil { needsLayout = true }
        configure()
    }

    func resize(_ geometry: AppleWindowGeometry) -> Bool {
        guard !detached, self.geometry != geometry else { return false }
        // A display-only output can reuse its retained scene immediately.
        // A window must first publish its new logical viewport, even if
        // another configuration or a hide/show intervenes.
        let previous = self.geometry
        if previous?.size != geometry.size { needsLayout = onTick != nil }
        self.geometry = geometry
        #if os(macOS)
        if transitioning, visible, let previous, previous.displayID == geometry.displayID,
            previous.scale == geometry.scale, previous.maximumFPS == geometry.maximumFPS,
            previous.refresh == geometry.refresh
        {
            // Sizes of one movement share the attachment, so a frame still
            // recording for the last size keeps its admission.
            configure(continuingTransition: true)
            return true
        }
        #endif
        configure()
        return true
    }

    func changeRange(_ extended: Bool, generation: UInt64) {
        guard gate.accepts(generation), self.extended != extended else { return }
        self.extended = extended
        configure(rangeChanged: true)
    }

    private func applyRange() {
        layer.pixelFormat = extended ? .rgba16Float : .bgra8Unorm
        layer.colorspace = CGColorSpace(
            name: extended ? CGColorSpace.extendedSRGB : CGColorSpace.sRGB)
        layer.wantsExtendedDynamicRangeContent = extended
    }

    private func configure(rangeChanged: Bool = false, continuingTransition: Bool = false) {
        guard !detached, let geometry else { return }
        // AppKit can reenter during a scene callback. Its old frame must
        // not publish geometry or input for the replacement attachment.
        awaitingPublication = nil
        if !continuingTransition {
            generation = gate.revoke()
            #if os(macOS)
            unanswered = nil
            #endif
        }
        if layer.contentsScale != geometry.scale { layer.contentsScale = geometry.scale }
        if layer.drawableSize != geometry.pixels { layer.drawableSize = geometry.pixels }
        #if os(macOS)
        // A moving window shows each frame in the transaction that moves it.
        if layer.presentsWithTransaction != transitioning {
            layer.presentsWithTransaction = transitioning
        }
        #endif
        if rangeChanged { applyRange() }
        executor.send(
            .configure(
                AppleAttachment(
                    output: self, layer: layer, generation: generation, geometry: geometry,
                    needsLayout: needsLayout, transitioning: transitioning, visible: visible,
                    extended: extended)))
        #if os(macOS)
        if transitioning && visible {
            // Whoever moves the window lays out once the scene has its size.
            // This queued turn covers a configuration nobody follows up. The
            // render inbox orders configuration before the publication.
            let target = FrameTarget.immediate(FrameTarget.nanoseconds(CACurrentMediaTime()))
            if gate.offer(target, generation: generation, requested: true) {
                Task { @MainActor in deliver() }
            }
        }
        #endif
    }

    func setHeadroom(_ headroom: Float) { self.headroom = headroom }

    func publish(target: FrameTarget, contextID: UInt32, root: UInt64?, input: [UInt64])
        -> UInt64?
    {
        guard !detached, awaitingPublication == target else { return nil }
        awaitingPublication = nil
        if services.publish(
            id: id, generation: generation, target: target, context: contextID, root: root,
            input: input, headroom: headroom
        ) {
            needsLayout = false
            #if os(macOS)
            if transitioning { unanswered = target }
            #endif
        }
        return services.nextAnimationEnd
    }

    func detach() {
        guard !detached else { return }
        detached = true
        _ = gate.revoke()
        onTick = nil
        services.remove(id)
    }
}
