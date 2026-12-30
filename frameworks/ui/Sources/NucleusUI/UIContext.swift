package import Layers

internal import protocol NucleusComposition.ContextIDAllocator

/// Stable semantic identity for a `View`.
///
/// A view ID belongs to the UI model. It is deliberately unrelated to a
/// `Layers.LayerID`: a publisher may materialize the same semantic tree
/// into different visual contexts, and each visual context owns its own layer
/// namespace.
public struct ViewID: RawRepresentable, Hashable, Sendable, Equatable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        precondition(rawValue != 0, "ViewID.zero is reserved")
        self.rawValue = rawValue
    }
}

/// Stable semantic identity for a `Window`.
public struct WindowID: RawRepresentable, Hashable, Sendable, Equatable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        precondition(rawValue != 0, "WindowID.zero is reserved")
        self.rawValue = rawValue
    }
}

package enum ViewDirtyDomain: CaseIterable, Hashable, Sendable {
    case structure
    case geometry
    case visibility
    case style
    case content
    case transform
    case scrolling
    case accessibility
    case animation
}

/// Per-domain semantic revisions for a view and for the dirty work below it.
///
/// Revisions come from the owning `UIContext`, so an ancestor can summarize a
/// descendant mutation by copying the same monotonically increasing value.
/// Publishers can therefore reject an entirely clean subtree without walking
/// it, while independent domains remain independently diffable.
package struct ViewDirtyGenerations: Sendable, Equatable {
    package var structure: UInt64 = 0
    package var geometry: UInt64 = 0
    package var visibility: UInt64 = 0
    package var style: UInt64 = 0
    package var content: UInt64 = 0
    package var transform: UInt64 = 0
    package var scrolling: UInt64 = 0
    package var accessibility: UInt64 = 0
    package var animation: UInt64 = 0

    /// Every domain uses the same increasing counter. A reader interested
    /// only in whether *anything* changed can retain one generation.
    var latest: UInt64 {
        max(
            max(structure, geometry), max(visibility, style),
            max(content, transform), max(scrolling, accessibility), animation)
    }

    package subscript(_ domain: ViewDirtyDomain) -> UInt64 {
        get {
            switch domain {
            case .structure: structure
            case .geometry: geometry
            case .visibility: visibility
            case .style: style
            case .content: content
            case .transform: transform
            case .scrolling: scrolling
            case .accessibility: accessibility
            case .animation: animation
            }
        }
        set {
            switch domain {
            case .structure: structure = newValue
            case .geometry: geometry = newValue
            case .visibility: visibility = newValue
            case .style: style = newValue
            case .content: content = newValue
            case .transform: transform = newValue
            case .scrolling: scrolling = newValue
            case .accessibility: accessibility = newValue
            case .animation: animation = newValue
            }
        }
    }
}

/// Semantic services and identity namespace shared by one retained UI graph.
///
/// This context contains no render layers, visual transaction buffers, or
/// registered paint content. A visual host is paired with it by `Application`
/// only while constructing a scene; views retain this semantic context alone.
@MainActor
public final class UIContext: ~Sendable {
    var labelLayouts = LabelLayouts()
    var deferringLayoutChanges = false
    // Only delivery owns the parent and window. Animated removal can
    // temporarily permit a different writer without redirecting damage.
    private struct DeliveryCursor {
        var window: Window?
        // In the tree being delivered, which keeps it alive.
        var parent: NodeView?
        var recipient: ViewID?
        var generation: UInt64 = 0
    }
    private var delivery = DeliveryCursor()
    var animatedWriter: ViewID?
    var arrangingViewID: ViewID? { animatedWriter ?? delivery.recipient }
    var deliveryWindow: Window? { delivery.window }

    func withFrameDelivery(in window: Window?, _ body: () -> Void) {
        // Nested layout is deferred. End every borrow before user code.
        precondition(deferringLayoutChanges && delivery.recipient == nil)
        delivery.window = window
        body()
        flushGeometry()
        delivery = DeliveryCursor()
    }

    /// Make a view the one whose children receive frames next.
    func selectDeliveryParent(_ parent: View) {
        flushGeometry()
        delivery.parent = NodeView(parent)
    }

    func arrange(_ node: View, in frame: Rect) {
        delivery.recipient = node.id
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.recipientChanges += 1
        #endif
        node.arrange(in: frame)
    }

    func isDelivering(to id: ViewID) -> Bool { delivery.recipient == id }

    /// Note a delivered frame. Its parent's ancestors hear once per parent.
    func recordGeometryWrite() -> UInt64 {
        let generation = allocateGeneration()
        delivery.generation = generation
        return generation
    }

    private(set) var hasActionPolicy = false

    func flushGeometry() {
        let generation = delivery.generation
        guard generation != 0 else { return }
        delivery.generation = 0
        delivery.parent?.borrow { $0.propagateGeometry(generation) }
    }
    var layoutEdits: [@MainActor () -> Void] = []
    private let namespace: UInt32
    private var nextViewOrdinal: UInt32 = 1
    private var nextWindowOrdinal: UInt32 = 1
    private var nextAnimationOrdinal: UInt64 = 1
    private var nextDragSessionOrdinal: UInt64 = 1
    private var nextAccessibilityOrdinal: UInt64 = 1
    private var nextGeneration: UInt64 = 1
    /// The newest generation that a reader of subtree summaries can have
    /// seen. A summary marked later than this already differs from every
    /// value read, so later edits below it have nothing to add.
    private(set) var observedGenerations: UInt64 = 0
    func observeGenerations() {
        observedGenerations = latestGeneration
    }
    var latestGeneration: UInt64 { nextGeneration - 1 }

    private struct ActiveTextInput {
        weak var context: TextInputContext?
    }
    /// The class last found to provide no layout baselines.
    final var classWithoutBaselines: ObjectIdentifier?
    private var activeTextInputs: [ActiveTextInput] = [] {
        didSet { tracksTextInput = !activeTextInputs.isEmpty }
    }
    private var tracksTextInput = false
    /// Whether any window has a view accepting composed text. Its input
    /// method follows the view's position, so only then must an edit find
    /// the window it moved in.
    var hasActiveTextInput: Bool {
        guard tracksTextInput else { return false }
        activeTextInputs.removeAll { $0.context?.activeClient == nil }
        return tracksTextInput
    }
    func textInputDidActivate(_ context: TextInputContext) {
        activeTextInputs.removeAll { $0.context == nil || $0.context === context }
        activeTextInputs.append(ActiveTextInput(context: context))
    }
    private var actionPolicyStack: [ActionPolicy] = [] {
        didSet { hasActionPolicy = !actionPolicyStack.isEmpty }
    }
    private var pendingTransactionCompletions: [TransactionCompletionHandle] = []
    package var valueAnimationRecords: [UInt64: ValueAnimationRecord] = [:]
    package var valueAnimationSlots: [ValueAnimationSlot: UInt64] = [:]
    var frameRequestHandler: (@MainActor () -> Void)?
    weak var frameRequestScene: WindowScene?
    /// Whether a frame was requested and has not run.
    var frameRequestPending = false
    /// Whether the context's frame is running: work it produces is the
    /// frame's own and asks for no other.
    var isRunningFrame = false
    package var valueAnimationLastPresentationNanoseconds: UInt64?
    /// The clock's time at that frame, and the interval frames follow at.
    var lastFrameInstant: UIClock.Instant?
    var frameIntervalNanoseconds: UInt64 = 16_666_667
    /// Whether someone reads the scene as each frame shows it, as an assistive
    /// client that cannot be answered on demand does.
    package var describesEveryFrame = false
    /// The frame asked for ahead of time, while nothing needs one sooner.
    var scheduledFrame: (time: UInt64, task: Task<Void, Never>)?
    /// Whether a frame is sampling animations at the time above.
    var isAdvancingAnimations = false
    var frameCallbackRecords: [UInt64: FrameCallbackRecord] = [:]
    var preparingScrollViews: [ObjectIdentifier: PreparingScrollView] = [:]
    /// The scroll views whose content moves by itself.
    var movingScrollViews: [ObjectIdentifier: MovingScrollView] = [:]
    /// The gesture recognizers waiting for time to pass.
    var timedGestures: [GestureRecognizer] = []

    package var pendingAccessibilityNotifications: [AccessibilityNotification] = []

    private struct EnvironmentConsumer {
        var link: ViewLink
        var nextFree = -1
    }

    private var environmentConsumers: [EnvironmentConsumer] = []
    private var firstFreeConsumer = -1
    private var consumerCount = 0
    private var notifyingConsumers = 0
    private var glyphConsumers: [ViewID: WeakGlyphConsumer] = [:]

    public let services: UIHostServices
    public let clock: UIClock
    public let imageRequests: ImageRequestPipeline
    public var glyphCatalog: GlyphCatalog? {
        didSet {
            guard glyphCatalog !== oldValue else { return }
            for consumer in glyphConsumers.values {
                consumer.value?.contextGlyphCatalogDidChange(
                    from: oldValue)
            }
        }
    }
    public private(set) var environment = UIEnvironment()
    /// Monotonic identity for values derived from the complete environment.
    ///
    /// Consumers that cache measurements use this instead of attempting to
    /// predict which environment fields a caller's measurement closure reads.
    public private(set) var environmentGeneration: UInt64 = 1

    /// Scene-local animation speed multiplier. Invalid values canonicalize to
    /// one so no duration reaching the renderer is NaN, infinite, or negative.
    public var animationSpeed: Double = 1 {
        didSet {
            guard animationSpeed.isFinite, animationSpeed > 0 else {
                animationSpeed = 1
                return
            }
        }
    }

    /// Opaque host identity used when semantic image requests are registered.
    ///
    /// The scalar identifies the host but owns no registered image or paint
    /// resource. Image ownership remains in `ImageResource`; visual paint
    /// ownership remains in the publisher.
    package let resourceHostHandle: UInt64
    package let runtimeHost: LayerRuntimeHost

    package init(
        services: UIHostServices,
        environment: UIEnvironment = UIEnvironment(),
        resourceHostHandle: UInt64 = 0,
        runtimeHost: LayerRuntimeHost,
        glyphCatalog: GlyphCatalog? = nil,
        clock: UIClock = .continuous
    ) {
        let namespace: UInt32
        do {
            namespace = try runtimeHost.operations.contextIDAllocator.reserve()
        } catch {
            preconditionFailure(
                "UIContext identity namespace allocation failed: \(error)")
        }
        self.services = services
        self.clock = clock
        self.imageRequests = ImageRequestPipeline(
            resourceHostHandle: resourceHostHandle,
            runtimeHost: runtimeHost,
            clock: clock,
            resolver: services.imageSourceResolver,
            diagnostic: { failure, request in
                services.report(
                    UIHostDiagnostic(
                        service: .image,
                        operation: "request-resource",
                        resourceIdentity: request.id.rawValue,
                        generation: request.cancellationGeneration,
                        failure: .image(failure)))
            })
        self.environment = environment
        self.glyphCatalog = glyphCatalog
        self.namespace = namespace
        self.resourceHostHandle = resourceHostHandle
        self.runtimeHost = runtimeHost
    }

    isolated deinit {
        runtimeHost.lifecycle.contextIDAllocator.release(namespace)
    }

    private static let releaseLimit = 64
    private var releaseDepth = 0
    private var unreleasedChildren: [[View]] = []

    /// Drop the children of a destroyed view. Destroying a child drops its
    /// own children in turn, so past a fixed depth the outermost call drops
    /// them instead. A tree of any depth then fits the machine stack.
    func releaseChildren(_ children: inout [View]) {
        guard releaseDepth < Self.releaseLimit else {
            unreleasedChildren.append(children)
            children = []
            return
        }
        releaseDepth += 1
        Self.drop(&children)
        if releaseDepth == 1 {
            while var next = unreleasedChildren.popLast() { Self.drop(&next) }
        }
        releaseDepth -= 1
    }

    /// The optimizer can move a release later within a function. Returning
    /// from a separate one puts it before the depth is read again.
    @inline(never) private static func drop(_ children: inout [View]) { children = [] }

    package func registerGlyphConsumer(_ view: GlyphView) {
        glyphConsumers[view.id] = WeakGlyphConsumer(view)
    }

    package func unregisterGlyphConsumer(_ id: ViewID) {
        glyphConsumers[id] = nil
    }

    /// Construct a detached semantic graph in this context.
    ///
    /// This is explicit test/tooling syntax. It installs no visual context and
    /// cannot create a renderable `WindowScene`; an embedder or app host must
    /// later pair the graph with its real visual context.
    public func construct<T>(
        _ body: () throws -> T
    ) rethrows -> T {
        try Application.withUIContext(self, body)
    }

    /// Construct a detached semantic graph across an asynchronous operation.
    ///
    /// The construction scope is task-local, so child tasks inherit the
    /// semantic owner without exposing a process-wide mutable context stack.
    /// As with the synchronous overload, this installs no visual context.
    public func construct<T>(
        _ body: nonisolated(nonsending) () async throws -> T
    ) async rethrows -> T {
        try await Application.withUIContext(self, body)
    }

    package func allocateViewID() -> ViewID {
        let ordinal = nextViewOrdinal
        nextViewOrdinal &+= 1
        precondition(
            nextViewOrdinal != 0 && nextViewOrdinal < 0x8000_0000,
            "UIContext view identity namespace exhausted")
        return ViewID(rawValue: (UInt64(namespace) << 32) | UInt64(ordinal))
    }

    package func allocateWindowID() -> WindowID {
        let ordinal = nextWindowOrdinal
        nextWindowOrdinal &+= 1
        precondition(
            nextWindowOrdinal != 0 && nextWindowOrdinal < 0x8000_0000,
            "UIContext window identity namespace exhausted")
        return WindowID(
            rawValue: (UInt64(namespace) << 32) | UInt64(0x8000_0000 | ordinal)
        )
    }

    package func allocateGeneration() -> UInt64 {
        let generation = nextGeneration
        nextGeneration &+= 1
        precondition(nextGeneration != 0, "UIContext dirty generation exhausted")
        return generation
    }

    package func allocateAnimationID() -> UInt64 {
        let animationID = nextAnimationOrdinal
        nextAnimationOrdinal &+= 1
        precondition(nextAnimationOrdinal != 0, "UIContext animation identity exhausted")
        return animationID
    }

    package func allocateDragSessionID() -> DragSessionID {
        let ordinal = nextDragSessionOrdinal
        nextDragSessionOrdinal &+= 1
        precondition(
            nextDragSessionOrdinal != 0,
            "drag session identity exhausted")
        return DragSessionID(context: namespace, ordinal: ordinal)
    }

    package func allocateAccessibilityID() -> AccessibilityID {
        let ordinal = nextAccessibilityOrdinal
        nextAccessibilityOrdinal &+= 1
        precondition(
            nextAccessibilityOrdinal != 0,
            "UIContext accessibility identity namespace exhausted")
        return AccessibilityID(context: namespace, ordinal: ordinal)
    }

    package func postAccessibilityNotification(
        _ notification: AccessibilityNotification
    ) {
        pendingAccessibilityNotifications.append(notification)
    }

    package func takeAccessibilityNotifications()
        -> [AccessibilityNotification]
    {
        defer {
            pendingAccessibilityNotifications.removeAll(
                keepingCapacity: true)
        }
        return pendingAccessibilityNotifications
    }

    package func effectiveAnimationDuration(_ duration: Double) -> Double {
        precondition(
            duration.isFinite && duration >= 0,
            "animation duration must be finite and nonnegative"
        )
        guard !environment.reducesMotion else { return 0 }
        return duration / animationSpeed
    }

    public func updateEnvironment(_ environment: UIEnvironment) {
        let next = UIEnvironment(
            reducesMotion: environment.reducesMotion,
            reducesTransparency: environment.reducesTransparency,
            increasesContrast: environment.increasesContrast,
            appearance: environment.appearance,
            textScale: environment.textScale)
        let changes = next.changes(from: self.environment)
        guard !changes.isEmpty else { return }
        self.environment = next
        environmentGeneration &+= 1
        precondition(
            environmentGeneration != 0,
            "UIContext environment generation exhausted")
        if changes.contains(.reducedMotion), next.reducesMotion {
            finishMotionScaledValueAnimationsForReducedMotion()
            for entry in movingScrollViews.values { entry.view?.finishMotion() }
        }

        // A callback can release another view, whose link then reads as nil.
        // Views it creates wait for the next update.
        notifyingConsumers += 1
        defer { notifyingConsumers -= 1 }
        for index in environmentConsumers.indices {
            guard let view = environmentConsumers[index].link.view else { continue }
            let relevant = view.environmentDependencies
                .intersection(changes)
            if !relevant.isEmpty {
                view.environmentDidChange(relevant)
            }
        }
    }

    func registerEnvironmentConsumer(_ view: View) -> Int {
        consumerCount += 1
        if firstFreeConsumer >= 0, notifyingConsumers == 0 {
            let index = firstFreeConsumer
            firstFreeConsumer = environmentConsumers[index].nextFree
            environmentConsumers[index] = EnvironmentConsumer(link: ViewLink(view))
            return index
        }
        environmentConsumers.append(EnvironmentConsumer(link: ViewLink(view)))
        return environmentConsumers.count - 1
    }

    func unregisterEnvironmentConsumer(_ index: Int) {
        consumerCount -= 1
        if consumerCount == 0, notifyingConsumers == 0 {
            environmentConsumers = []
            firstFreeConsumer = -1
        } else {
            environmentConsumers[index] = EnvironmentConsumer(
                link: ViewLink(nil), nextFree: firstFreeConsumer)
            firstFreeConsumer = index
        }
    }

    package var currentActionPolicy: ActionPolicy {
        hasActionPolicy ? actionPolicyStack.last ?? .none : .none
    }

    package func pushActionPolicy(_ policy: ActionPolicy) {
        actionPolicyStack.append(policy)
    }

    package func replaceCurrentActionPolicy(_ policy: ActionPolicy) {
        precondition(!actionPolicyStack.isEmpty, "no semantic transaction is active")
        actionPolicyStack[actionPolicyStack.count - 1] = policy
    }

    package func popActionPolicy() {
        precondition(!actionPolicyStack.isEmpty, "semantic transaction stack underflow")
        actionPolicyStack.removeLast()
    }

    package func withActionPolicy<T>(
        _ policy: ActionPolicy,
        _ body: () throws -> T
    ) rethrows -> T {
        pushActionPolicy(policy)
        defer { popActionPolicy() }
        return try body()
    }

    package func enqueueTransactionCompletion(
        _ handle: TransactionCompletionHandle
    ) {
        pendingTransactionCompletions.append(handle)
    }

    package func takeTransactionCompletions() -> [TransactionCompletionHandle] {
        defer { pendingTransactionCompletions.removeAll(keepingCapacity: true) }
        return pendingTransactionCompletions
    }
}
