package import Layers
internal import BitmeadowAnimation
public import BitmeadowGeometry
public import BitmeadowComposition
public import BitmeadowGraphics

@MainActor
open class View: Responder, Accessible, ~Sendable {
    public let id: ViewID
    public let accessibilityID: AccessibilityID
    public let uiContext: UIContext
    private var environmentIndex = -1
    /// Distinguish work for an earlier attachment of the same view.
    var attachmentGeneration: UInt64 = 0
    package let semanticLayerKind: Layers.LayerKind
    private(set) final var parentLink = ViewLink(nil)
    final var parentView: View? {
        get { parentLink.view }
        set {
            parentUsesIntrinsicSize = true
            parentLink = ViewLink(newValue)
            updateAppearanceInheritance(from: newValue)
        }
    }

    // A false value proves that both lookups can go straight to the
    // environment. Losing a weak parent can leave a conservative true.
    private(set) var hasAppearanceOverrides = false

    private func updateAppearanceInheritance(from parent: View?) {
        let active =
            appearance != nil || paletteOverride != nil
            || parent?.hasAppearanceOverrides == true
        guard active != hasAppearanceOverrides else { return }
        hasAppearanceOverrides = active
        for child in childViews {
            child.updateAppearanceInheritance(from: self)
        }
    }

    enum ChildSlot {
        case ordinary, arranged, foreign, document
        var participates: Bool { self == .arranged || self == .foreign }
    }
    final var childSlot = ChildSlot.ordinary
    private var parentUsesIntrinsicSize = true

    /// What most views never have. One empty slot keeps it out of their
    /// construction and release. Reading a default never allocates.
    private final class Extras {
        weak var parentWindow: Window?
        weak var owningViewController: ViewController?
        var semanticBackdropMaterial = BackdropMaterial.none
        var dirtyOthers: [Int32] = []
        var otherPendingLayout: [Int32] = []
        var otherPendingDisplay: [Int32] = []
        var partialDamage: PartialDamage?
        var paletteOverride: Override<Palette>?
        var transformOverride: Override<Transform>?
        var presentationOverride: Override<ViewLayerPresentation>?
        var shadowOverride: Override<Shadow>?
        var accessibilityStorage: AccessibilityStorage?
        var storedMutationActionPolicies: [ViewDirtyDomain: ActionPolicy] = [:]
        var interaction: Interaction?
        var storedDropDestinationGeneration: UInt64 = 1
        var preparedContentRect: Rect?
        var animations: Animations?
        var propertyLinks: [LinkedProperty: ViewPropertyLink] = [:]
        var scrollEffects: ViewScrollEffects?
        var ownedObservationTokens: [ObjectIdentifier: RetainedObservationToken] = [:]
        var storedFadeTargetOpacity: Double?
        var removalTransaction: LayoutRemovalTransaction?
        var layoutContainer: (any LayoutContainer)?
        var externalLayerFrame: ExternalLayerFrame?
        var focusKey: String?
        var ringVisual: GraphicsContext.Visual<RingInputs>?
        var trackingAreas: [TrackingArea] = []
        var gestureRecognizers: [GestureRecognizer] = []
    }
    private final var extras: Extras?
    private final var activeExtras: Extras {
        if let extras { return extras }
        let created = Extras()
        extras = created
        return created
    }
    final var storedGestureRecognizers: [GestureRecognizer] {
        get { extras?.gestureRecognizers ?? [] }
        set { if !newValue.isEmpty || extras != nil { activeExtras.gestureRecognizers = newValue } }
    }
    final var parentWindow: Window? {
        get { extras?.parentWindow }
        set { if newValue != nil || extras != nil { activeExtras.parentWindow = newValue } }
    }
    final var owningViewController: ViewController? {
        get { extras?.owningViewController }
        set { if newValue != nil || extras != nil { activeExtras.owningViewController = newValue } }
    }
    final package var semanticBackdropMaterial: BackdropMaterial {
        get { extras?.semanticBackdropMaterial ?? .none }
        set {
            if newValue != .none || extras != nil {
                activeExtras.semanticBackdropMaterial = newValue
            }
        }
    }
    final private(set) var childViews: [View]
    /// Edit the children outside their property. No other access to it can
    /// then overlap the edit, so every read of it goes unchecked.
    final func editChildren(_ edit: (inout [View]) -> Void) {
        var children: [View] = []
        swap(&children, &childViews)
        edit(&children)
        childViews = children
    }
    /// This view's position among its parent's children.
    final var siblingIndex: Int32 = 0
    // Children with changes to publish: a run of positions, and the ones
    // outside it. Positions hold until a structure change, after which the
    // publisher visits every child.
    private var dirtyStart: Int32 = 0
    private var dirtyEnd: Int32 = 0
    private final var dirtyOthers: [Int32] {
        get { extras?.dirtyOthers ?? [] }
        _modify { yield &activeExtras.dirtyOthers }
    }
    /// The generation after which the children above were recorded, and the
    /// one at which this view was recorded among its parent's.
    private var dirtyChildrenSince: UInt64 = 0
    private var dirtyGeneration: UInt64 = 0
    final var intrinsicContentSizeNeedsUpdate: Bool
    final var propertiesNeedUpdate = true
    final var subtreePropertiesNeedUpdate = false
    final var layoutNeedsUpdate = false
    final var displayNeedsUpdate: Bool
    private var fullDisplayDamage = false
    final var propertyObservation: ViewObservation?
    final var pendingLayout = PendingChildren()
    final var otherPendingLayout: [Int32] {
        get { extras?.otherPendingLayout ?? [] }
        _modify { yield &activeExtras.otherPendingLayout }
    }
    /// Whether some descendant needs layout, even if this view does not. Without
    /// it `layoutIfNeeded` has to walk every view on every pass to find out.
    final var subtreeLayoutNeedsUpdate: Bool { !pendingLayout.isEmpty }
    final var hasLayoutWork: Bool { layoutNeedsUpdate || subtreeLayoutNeedsUpdate }
    final var pendingDisplay = PendingChildren.all
    final var subtreeDisplayNeedsUpdate: Bool { !pendingDisplay.isEmpty }
    final var otherPendingDisplay: [Int32] {
        get { extras?.otherPendingDisplay ?? [] }
        _modify { yield &activeExtras.otherPendingDisplay }
    }
    private(set) final var cachedAppearance: PaintAppearance = .empty
    package var cachedRecording: PaintRecording { cachedAppearance.recording }

    /// A general recording can stretch after display. Anchored text always
    /// binds at its own ink extent, independent of the current view size.
    final var paintKey: PaintAppearance {
        let key = cachedAppearance
        if key.recording.anchorsText || key.recording.isEmpty { return key }
        let width = Float(frame.size.width)
        let height = Float(frame.size.height)
        if key.width == width, key.height == height { return key }
        return PaintAppearance(key.recording, width: width, height: height)
    }
    // Full invalidations (including every initial resize) need no rectangles.
    // A pending partial repaint and the last recording's damage can coexist.
    private final class PartialDamage {
        var cached: Rect?
        var baseContentGeneration: UInt64 = 0
        var pending: Rect?
    }
    private final var partialDamage: PartialDamage? {
        get { extras?.partialDamage }
        set { if newValue != nil || extras != nil { activeExtras.partialDamage = newValue } }
    }
    var cachedPaintDamage: Rect? { partialDamage?.cached }
    var paintDamageBase: UInt64? { partialDamage?.baseContentGeneration }
    var pendingDisplayDamage: Rect? { fullDisplayDamage ? .zero : partialDamage?.pending }

    func invalidateAllPaint() {
        fullDisplayDamage = true
        partialDamage?.pending = nil
    }

    func invalidatePartialPaint(_ rect: Rect) {
        guard !fullDisplayDamage else { return }
        if !displayNeedsUpdate {
            if partialDamage == nil { partialDamage = PartialDamage() }
            partialDamage!.pending = rect
        } else if let pending = partialDamage?.pending {
            partialDamage?.pending = pending.union(rect)
        }
    }

    func takePaintDamage() -> Rect? {
        fullDisplayDamage = false
        let damage = partialDamage?.pending
        partialDamage?.pending = nil
        return damage
    }

    func finishPaint(_ change: PaintAppearance?, damage: Rect?) {
        if let appearance = change {
            cachedAppearance = appearance
            // A nested display during draw may have cleared the previous damage.
            if damage != nil && partialDamage == nil { partialDamage = PartialDamage() }
            partialDamage?.cached = damage
            partialDamage?.baseContentGeneration = dirtyGenerations.content
            recordMutation(.content)
        }
        if let partialDamage, partialDamage.cached == nil, partialDamage.pending == nil {
            self.partialDamage = nil
        }
    }
    // Empty views carry no theme, decoration, drag or animation payload.
    // Each capability has its own lifetime and default reads never allocate.
    private final class Override<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
        static func store(_ value: Value?, in slot: inout Override?) {
            guard let value else {
                slot = nil
                return
            }
            if let slot { slot.value = value } else { slot = Override(value) }
        }
    }
    private final var paletteOverride: Override<Palette>? {
        get { extras?.paletteOverride }
        set { if newValue != nil || extras != nil { activeExtras.paletteOverride = newValue } }
    }
    private var styleOverride: Override<ViewStyle>?
    private final var transformOverride: Override<Transform>? {
        get { extras?.transformOverride }
        set { if newValue != nil || extras != nil { activeExtras.transformOverride = newValue } }
    }
    private final var presentationOverride: Override<ViewLayerPresentation>? {
        get { extras?.presentationOverride }
        set { if newValue != nil || extras != nil { activeExtras.presentationOverride = newValue } }
    }
    private final var shadowOverride: Override<Shadow>? {
        get { extras?.shadowOverride }
        set { if newValue != nil || extras != nil { activeExtras.shadowOverride = newValue } }
    }

    package var storedStyle: ViewStyle {
        get { styleOverride?.value ?? .none }
        set {
            Override.store(newValue == .none ? nil : newValue, in: &styleOverride)
        }
    }
    // Read default properties without allocating. The first mutation
    // installs the record and subsequent field edits borrow it in place.
    private final class AccessibilityStorage {
        var properties = AccessibilityProperties()
        var children: [any Accessible]?
        var provider: (@MainActor () -> [AccessibilityVirtualElement])?
        var actions: [AccessibilityAction: @MainActor (AccessibilityActionRequest) -> Bool] = [:]
    }
    private final var accessibilityStorage: AccessibilityStorage? {
        get { extras?.accessibilityStorage }
        set { if newValue != nil || extras != nil { activeExtras.accessibilityStorage = newValue } }
    }
    private var activeAccessibility: AccessibilityStorage {
        if let accessibilityStorage { return accessibilityStorage }
        let storage = AccessibilityStorage()
        accessibilityStorage = storage
        return storage
    }
    var storedAccessibilityProperties: AccessibilityProperties {
        get { accessibilityStorage?.properties ?? AccessibilityProperties() }
        _modify {
            yield &activeAccessibility.properties
        }
    }
    var storedAccessibilityChildren: [any Accessible]? {
        get { accessibilityStorage?.children }
        set {
            if let newValue {
                activeAccessibility.children = newValue
            } else {
                accessibilityStorage?.children = nil
            }
        }
    }
    /// This view as a virtualized collection, when it is one.
    var accessibilityCollection: (any AccessibilityCollection)? { nil }
    var storedAccessibilityVirtualChildrenProvider:
        (@MainActor () -> [AccessibilityVirtualElement])?
    {
        get { accessibilityStorage?.provider }
        set {
            if let newValue {
                activeAccessibility.provider = newValue
            } else {
                accessibilityStorage?.provider = nil
            }
        }
    }
    var storedAccessibilityActions:
        [AccessibilityAction: @MainActor (AccessibilityActionRequest) -> Bool]
    {
        get { accessibilityStorage?.actions ?? [:] }
        _modify { yield &activeAccessibility.actions }
    }
    package var storedTransform: Transform { transformOverride?.value ?? .identity }
    final var storedMutationActionPolicies: [ViewDirtyDomain: ActionPolicy] {
        extras?.storedMutationActionPolicies ?? [:]
    }
    private final var hasMutationActionPolicies: Bool {
        extras?.storedMutationActionPolicies.isEmpty == false
    }
    private final class Interaction {
        var menu: (@MainActor () -> Menu)?
        var source: DragSourceConfiguration?
        var destination: DropDestinationConfiguration?
    }
    private final var interaction: Interaction? {
        get { extras?.interaction }
        set { if newValue != nil || extras != nil { activeExtras.interaction = newValue } }
    }
    private func trimInteraction() {
        if let interaction, interaction.menu == nil, interaction.source == nil,
            interaction.destination == nil
        {
            self.interaction = nil
        }
    }
    var storedContextMenuProvider: (@MainActor () -> Menu)? {
        get { interaction?.menu }
        set {
            if interaction == nil && newValue != nil { interaction = Interaction() }
            interaction?.menu = newValue
            if newValue == nil { trimInteraction() }
        }
    }
    var storedDragSource: DragSourceConfiguration? {
        get { interaction?.source }
        set {
            if interaction == nil && newValue != nil { interaction = Interaction() }
            interaction?.source = newValue
            if newValue == nil { trimInteraction() }
        }
    }
    var storedDropDestination: DropDestinationConfiguration? {
        get { interaction?.destination }
        set {
            if interaction == nil && newValue != nil { interaction = Interaction() }
            interaction?.destination = newValue
            if newValue == nil { trimInteraction() }
        }
    }
    final package var storedDropDestinationGeneration: UInt64 {
        get { extras?.storedDropDestinationGeneration ?? 1 }
        set {
            if newValue != 1 || extras != nil {
                activeExtras.storedDropDestinationGeneration = newValue
            }
        }
    }
    final class Animations {
        var requests: [LayerAnimationKeyPath: ViewAnimationRequest] = [:]
        var handles: [UInt64: AnimationHandle] = [:]
        var current: [LayerAnimationKeyPath: UInt64] = [:]
    }
    final var animations: Animations? {
        get { extras?.animations }
        set { if newValue != nil || extras != nil { activeExtras.animations = newValue } }
    }
    /// What the view's presented properties follow.
    final var scrollEffects: ViewScrollEffects? {
        get { extras?.scrollEffects }
        set { if newValue != nil || extras != nil { activeExtras.scrollEffects = newValue } }
    }
    final var propertyLinks: [LinkedProperty: ViewPropertyLink] {
        get { extras?.propertyLinks ?? [:] }
        set { if !newValue.isEmpty || extras != nil { activeExtras.propertyLinks = newValue } }
    }
    var activeAnimations: Animations {
        if let animations { return animations }
        let state = Animations()
        animations = state
        return state
    }
    final package var ownedObservationTokens: [ObjectIdentifier: RetainedObservationToken] {
        get { extras?.ownedObservationTokens ?? [:] }
        _modify { yield &activeExtras.ownedObservationTokens }
    }
    final package var storedFadeTargetOpacity: Double? {
        get { extras?.storedFadeTargetOpacity }
        set {
            if newValue != nil || extras != nil { activeExtras.storedFadeTargetOpacity = newValue }
        }
    }
    final var dirtyGenerations: ViewDirtyGenerations
    private var subtreeGenerations = ViewDirtyGenerations()
    final var subtreeDirtyGenerations: ViewDirtyGenerations {
        // A callback may query accessibility or publish during arrangement.
        uiContext.flushGeometry()
        uiContext.observeGenerations()
        return subtreeGenerations
    }

    private var storedFrame: Rect
    private var storedAlphaValue: Double
    private var storedBoundsOrigin: Point
    private var storedIsHidden: Bool
    private var storedClipsToBounds: Bool
    private var storedIsHitTestingEnabled: Bool
    /// Whether the pointer is in a tracking area of this view. The scene
    /// knows when the pointer has crossed into a sibling.
    public internal(set) var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            hoverStateDidChange()
        }
    }

    final var authoredLayout = AuthoredStyle.initial
    final var layoutAttachment: LayoutAttachment?
    var measuringLayout = false
    // Conformance is a property of the concrete view, independent of
    // membership and offers. Never cache the provider or its metrics here.
    private var lacksLayoutBaselines = false
    final var layoutBaselineProvider: (any LayoutBaselineProviding)? {
        if lacksLayoutBaselines { return nil }
        // Runs of one class are common, and the cast searches conformances.
        let concrete = ObjectIdentifier(type(of: self))
        if uiContext.classWithoutBaselines != concrete {
            if let provider = self as? any LayoutBaselineProviding { return provider }
            uiContext.classWithoutBaselines = concrete
        }
        lacksLayoutBaselines = true
        return nil
    }
    final var detachedLayout: DetachedLayout?
    final var layoutMemberCount = 0
    final var usesLayoutSolver: Bool { layoutMemberCount > 0 || extras?.layoutContainer != nil }

    /// The algorithm for this view's arranged children. Set to nil to
    /// resume the stack or grid described by the layout style.
    public final var layoutContainer: (any LayoutContainer)? {
        get { extras?.layoutContainer }
        set {
            if uiContext.deferringLayoutChanges {
                uiContext.layoutEdits.append { self.layoutContainer = newValue }
                return
            }
            guard newValue != nil || extras?.layoutContainer != nil else { return }
            activeExtras.layoutContainer = newValue
            invalidateLayout(.style)
        }
    }
    var explicitSize: Size?
    final var removalTransaction: LayoutRemovalTransaction? {
        get { extras?.removalTransaction }
        set { if newValue != nil || extras != nil { activeExtras.removalTransaction = newValue } }
    }
    var storedLayoutDirection = LayoutDirection.leftToRight
    public var appearance: Appearance? {
        didSet {
            guard appearance != oldValue else { return }
            updateAppearanceInheritance(from: parentView)
            notifyEffectiveAppearanceChanged()
        }
    }
    public var palette: Palette? {
        get { paletteOverride?.value }
        set {
            guard newValue != paletteOverride?.value else { return }
            Override.store(newValue, in: &paletteOverride)
            updateAppearanceInheritance(from: parentView)
            notifyEffectiveAppearanceChanged()
        }
    }

    public override init() {
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        #endif
        let uiContext = Application.currentUIContext
        self.id = uiContext.allocateViewID()
        self.accessibilityID = uiContext.allocateAccessibilityID()
        self.uiContext = uiContext
        self.semanticLayerKind = .container
        self.childViews = []
        self.intrinsicContentSizeNeedsUpdate = false
        self.displayNeedsUpdate = true
        self.dirtyGenerations = ViewDirtyGenerations()
        self.storedFrame = .zero
        self.storedIsHidden = false
        self.storedAlphaValue = 1
        self.storedBoundsOrigin = .zero
        self.storedClipsToBounds = false
        self.storedIsHitTestingEnabled = true
        super.init()
        #if LAYOUT_PHASES
        let registration = ContinuousClock.now
        #endif
        environmentIndex = uiContext.registerEnvironmentConsumer(self)
        #if LAYOUT_PHASES
        let end = ContinuousClock.now
        ViewLayoutDiagnostics.current.initializing += start.duration(to: registration)
        ViewLayoutDiagnostics.current.registering += registration.duration(to: end)
        #endif
    }

    init(layerDescriptor: LayerDescriptor) {
        let uiContext = Application.currentUIContext
        self.id = uiContext.allocateViewID()
        self.accessibilityID = uiContext.allocateAccessibilityID()
        self.uiContext = uiContext
        self.semanticLayerKind = layerDescriptor.kind
        self.childViews = []
        self.intrinsicContentSizeNeedsUpdate = false
        self.displayNeedsUpdate = true
        self.dirtyGenerations = ViewDirtyGenerations()
        self.storedFrame = layerDescriptor.frame
        self.storedIsHidden = layerDescriptor.isHidden
        self.storedAlphaValue = layerDescriptor.opacity
        self.storedBoundsOrigin = .zero
        self.storedClipsToBounds = false
        self.storedIsHitTestingEnabled = true
        super.init()
        semanticBackdropMaterial = layerDescriptor.backdropMaterial
        if layerDescriptor.shadow != .none { shadowOverride = Override(layerDescriptor.shadow) }
        environmentIndex = uiContext.registerEnvironmentConsumer(self)
    }

    // Every public subclass declares `isolated deinit {}`, even an empty one:
    // Swift 6.4 prints an inherited isolated deinit as nonisolated in the
    // module interface, which then fails verification. The declaration
    // changes nothing at runtime, since an override must keep the isolation.
    isolated deinit {
        if extras != nil {
            removalTransaction?.cancel()
            cancelOwnedObservations()
            cancelOwnedAnimationHandles()
        }
        let context = uiContext
        context.unregisterEnvironmentConsumer(environmentIndex)
        context.cancelAnimations(owner: self)
        context.cancelFrameCallbacks(owner: self)
        if let attachment = layoutAttachment.take() {
            #if LAYOUT_PHASES
            let start = ContinuousClock.now
            defer { ViewLayoutDiagnostics.current.retiring += start.duration(to: .now) }
            #endif
            attachment.store.remove(attachment.slot)
        }
        guard !childViews.isEmpty else { return }
        // The link reads as nil from the last release. A child can already
        // have another parent by the time this isolated deinit runs.
        for child in childViews where owns(child) {
            child.parentLink = ViewLink(nil)
            child.clearOrphanedMembership()
        }
        var children: [View] = []
        swap(&children, &childViews)
        context.releaseChildren(&children)
    }

    private func clearOrphanedMembership() {
        parentUsesIntrinsicSize = true
        if childSlot.participates && usesLayoutSolver { layoutNeedsUpdate = true }
        childSlot = .ordinary
    }

    public func addSubview(_ child: View) {
        insertSubview(child, at: childViews.count)
    }

    /// Whether this parent needs layout when a manually placed child's
    /// intrinsic size changes. Enabled by default on each new attachment.
    /// Disable only when placement depends on neither the child's measurements
    /// nor its baselines. Enabling again schedules layout immediately.
    /// Other children, including arranged members, are unaffected.
    public func setIntrinsicSizeDependency(on child: View, enabled: Bool) {
        if uiContext.deferringLayoutChanges {
            uiContext.layoutEdits.append {
                self.setIntrinsicSizeDependency(on: child, enabled: enabled)
            }
            return
        }
        guard owns(child), child.childSlot == .ordinary,
            child.parentUsesIntrinsicSize != enabled
        else { return }
        child.parentUsesIntrinsicSize = enabled
        if enabled { setNeedsLayout() }
    }

    /// Inserts or reorders a native child. Invalid indices leave both trees intact.
    public func insertSubview(_ child: View, at requestedIndex: Int) {
        if uiContext.deferringLayoutChanges {
            uiContext.layoutEdits.append { self.insertSubview(child, at: requestedIndex) }
            return
        }
        guard canAdopt(child) else { return }
        insertValidatedSubview(child, at: requestedIndex, owner: child.parentView)
    }

    // Both arranged and ordinary insertion validate adoption before this
    // step. Resolve ownership once, before detach or appearance callbacks.
    func insertValidatedSubview(_ child: View, at requestedIndex: Int, owner: View?) {
        let currentIndex = owner === self ? indexOfChild(child) : nil
        let finalCount =
            childViews.count
            - (currentIndex == nil ? 0 : 1)
        guard (0...childViews.count).contains(requestedIndex) else { return }
        let index = min(requestedIndex, finalCount)
        if currentIndex == index {
            return
        }
        if let currentIndex {
            editChildren {
                $0.remove(at: currentIndex)
                $0.insert(child, at: index)
            }
            reindexChildren(startingAt: min(currentIndex, index), through: max(currentIndex, index))
            layoutMembershipChanged()
            markSubtreeNeedsDisplay()
            recordMutation(.structure)
            return
        }

        // A detached view and its new parent share a UI context. Without
        // overrides, attachment cannot change the environment it resolves.
        let attached =
            owner != nil || child.parentWindow != nil || child.owningViewController != nil
        if !attached, child.childSlot != .ordinary {
            // Its former parent has been released but has yet to clear the slot.
            child.clearOrphanedMembership()
        }
        if attached || hasAppearanceOverrides {
            let appearance = child.effectiveAppearance
            let palette = child.effectivePalette
            if attached { child.detachFromSwiftTree() }
            adoptSubview(child, at: index)
            if appearance != child.effectiveAppearance || palette != child.effectivePalette {
                child.notifyEffectiveAppearanceChanged()
            }
        } else {
            adoptSubview(child, at: index)
        }
        // The new child carries its own dirty state; the ancestors that will run
        // the next pass have to learn there is now work under them.
        if child.layoutNeedsUpdate || child.subtreeLayoutNeedsUpdate {
            scheduleLayoutChild(child)
        }
        markSubtreeNeedsDisplay()
        recordMutation(.structure)
    }

    private func adoptSubview(_ child: View, at index: Int) {
        if index == childViews.endIndex {
            appendNativeChild(child)
        } else {
            editChildren { $0.insert(child, at: index) }
            reindexChildren(startingAt: index)
        }
        child.parentView = self
        if child.hasPropertyWork { markSubtreeNeedsProperties() }
        if index + 1 < childViews.count, layoutMemberCount > 0 {
            layoutAttachment!.store.membersChanged(self)
        }
    }

    public func removeFromSuperview() {
        detachFromSwiftTree()
    }

    /// Remove direct children as one structural mutation. Hosts that receive a
    /// transaction-sized teardown use this instead of repeatedly shifting and
    /// reindexing the same sibling array.
    public func removeSubviews(_ children: [View]) {
        if uiContext.deferringLayoutChanges {
            uiContext.layoutEdits.append { self.removeSubviews(children) }
            return
        }
        var removed = Array(repeating: false, count: childViews.count)
        var count = 0
        for child in children {
            guard let index = indexOfChild(child), !removed[index] else { continue }
            removed[index] = true
            count += 1
        }
        guard count > 0 else { return }

        var retained: [View] = []
        var firstRemoval = childViews.count
        var tail = 0
        retained.reserveCapacity(childViews.count - count)
        for (index, child) in childViews.enumerated() {
            guard removed[index] else {
                retained.append(child)
                tail += 1
                continue
            }
            firstRemoval = min(firstRemoval, retained.count)
            tail = 0
            child.notifyRetainedHierarchyWillDetach()
            child.window?.windowScene?.cancelInputSequences(capturedBy: child)
            if let owningViewController = child.owningViewController,
                owningViewController.rootView === child
            {
                owningViewController.clearLoadedView()
            }
            if child.childSlot.participates { detachLayoutChild(child) }
            child.parentView = nil
            child.childSlot = .ordinary
            child.parentWindow = nil
            child.owningViewController = nil
        }
        childViews = retained
        reindexChildren(startingAt: 0)
        layoutMembershipChanged()
        markSubtreeNeedsDisplay()
        recordMutation(.structure)
    }

    /// Called before this view leaves a retained hierarchy or its owning scene
    /// disconnects. Subclasses cancel work whose result must not outlive that
    /// attachment. The callback runs parent-before-child.
    open func retainedHierarchyWillDetach() {
        window?.windowScene?.dragParticipantWillDetach(self)
    }

    /// Apply a batched semantic update. Publication diffs the resulting model
    /// state into one visual transaction.
    public func setProperties(_ properties: ViewProperties) {
        if let frame = properties.frame {
            self.frame = frame
        }
        if let isHidden = properties.isHidden {
            self.isHidden = isHidden
        }
        if let backdropMaterial = properties.backdropMaterial,
            backdropMaterial != semanticBackdropMaterial
        {
            semanticBackdropMaterial = backdropMaterial
            recordMutation(.style)
        }
    }

    /// Live semantic frame, mirroring `NSView.frame`.
    public var frame: Rect {
        get { storedFrame }
        set {
            if uiContext.deferringLayoutChanges && uiContext.arrangingViewID != id {
                deferFrame(newValue)
                return
            }
            commitFrame(newValue)
        }
    }

    // Keep resilient rectangle capture off ordinary writes. Always enqueue
    // before comparing: a prior deferred write can change the live frame.
    @inline(never)
    private func deferFrame(_ rect: Rect) {
        uiContext.layoutEdits.append { self.frame = rect }
    }

    // The view owns the committed rectangle even after detachment. A
    // logical result is only a proposal until arrange accepts it.
    private func commitFrame(_ rect: borrowing Rect, fromArrange: Bool = false) {
        let sizeChanged: Bool
        // Compare outside the property, which no other access then overlaps.
        var next = storedFrame
        switch next.commit(rect) {
        case .invalid:
            preconditionFailure("a view frame must be finite with nonnegative dimensions")
        case .unchanged: return
        case .translated: sizeChanged = false
        case .resized: sizeChanged = true
        }
        storedFrame = next
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.frameWrites += 1
        if !sizeChanged { ViewLayoutDiagnostics.current.translatedFrames += 1 }
        #endif
        // Overrides and animated removals may assign through the setter.
        // Only a resize outside arrangement changes the explicit size.
        if sizeChanged && !fromArrange && uiContext.arrangingViewID != id {
            assignExplicitSize(rect)
        }
        if uiContext.isDelivering(to: id) {
            recordDeliveredGeometry()
        } else {
            recordMutation(.geometry)
        }
        if sizeChanged {
            setNeedsLayout()
            // Geometry still publishes and damages both placements. Only
            // the existing complete drawing can waive a new display pass.
            if styleOverride == nil, let widths = cachedRecording.anchoring?.widths,
                widths.contains(rect.size.width), let layout = cachedRecording.anchoredLayout,
                layout.isCurrent(in: uiContext.services.textSystem),
                anchoredDrawingHolds(atWidth: rect.size.width)
            {
                return
            }
            setNeedsDisplay()
        }
    }

    /// Whether the anchored drawing in `cachedRecording` is the one a view
    /// `width` wide draws, for a width its recording admits. A label asks
    /// the layout it drew, which tells the widths that break its text
    /// alike.
    func anchoredDrawingHolds(atWidth width: Double) -> Bool { true }

    // Keep Size metadata and the invalidation walk off the arrangement path.
    @inline(never)
    private func assignExplicitSize(_ rect: borrowing Rect) {
        explicitSize = rect.size
        if childSlot.participates { invalidateLayout(.content) }
    }

    /// Hides and collapses a layout member. Use `layoutStyle.visibility` to reserve space.
    public var isHidden: Bool {
        get { storedIsHidden || authoredLayout.visibility != .visible }
        set {
            if uiContext.deferringLayoutChanges {
                uiContext.layoutEdits.append { self.isHidden = newValue }
                return
            }
            guard newValue != storedIsHidden else { return }
            storedIsHidden = newValue
            if childSlot.participates { invalidateLayout(.style) }
            recordMutation(.visibility)
        }
    }

    var collapsesLayout: Bool { storedIsHidden && childSlot.participates }

    public var alphaValue: Double {
        get { storedAlphaValue }
        set {
            precondition(
                newValue.isFinite,
                "view alpha must be finite")
            let value = min(max(0, newValue), 1)
            guard value != storedAlphaValue else { return }
            storedAlphaValue = value
            recordMutation(.visibility)
        }
    }

    /// This view's own coordinate system, mirroring `NSView.bounds`.
    ///
    /// The size is the frame's size — a view's size is its frame's, and `bounds`
    /// reports it rather than owning it. The *origin* is this view's alone: it
    /// translates between these coordinates and the view's contents, so a view
    /// with `bounds.origin == (0, 40)` shows its contents shifted up by forty
    /// points without any child's `frame` changing.
    ///
    /// That separation is the point. `arrange(in:)` rewrites child frames on
    /// every layout pass, so a scroll offset stored there would be destroyed and
    /// have to be re-applied by every container forever. Layout never writes
    /// `bounds.origin`, and so stays unaware that scrolling exists.
    public var bounds: Rect {
        get {
            Rect(origin: storedBoundsOrigin, size: storedFrame.size)
        }
        set {
            // Size is the frame's to own; assigning it here would contradict
            // layout on the next pass. Only the origin is stored.
            boundsOrigin = newValue.origin
        }
    }

    /// The bounds origin, stored. Assigning it moves this view's contents
    /// without touching a single child frame or re-recording any drawing: the
    /// children's layers are placed relative to it, so a scroll is one property
    /// update rather than one per child.
    public var boundsOrigin: Point {
        get { storedBoundsOrigin }
        set {
            precondition(
                newValue.isFinite,
                "a view bounds origin must be finite")
            guard newValue != storedBoundsOrigin else { return }
            storedBoundsOrigin = newValue
            recordMutation(.scrolling)
        }
    }

    /// Whether this view clips its contents to its bounds.
    ///
    /// Corresponds to `NSView.clipsToBounds`. Hit testing respects it as well as
    /// drawing: a child scrolled out of sight must not receive a click, and this
    /// is what makes it out of sight.
    public var clipsToBounds: Bool {
        get { storedClipsToBounds }
        set {
            guard newValue != storedClipsToBounds else { return }
            storedClipsToBounds = newValue
            recordMutation(.style)
        }
    }

    public var transform: Transform {
        get { storedTransform }
        set {
            precondition(
                newValue.isFinite,
                "a view transform must be finite")
            guard newValue != storedTransform else { return }
            Override.store(newValue == .identity ? nil : newValue, in: &transformOverride)
            recordMutation(.transform)
        }
    }

    public var style: ViewStyle {
        get { storedStyle }
        set {
            guard newValue != storedStyle else { return }
            storedStyle = newValue
            recordMutation(.style)
            setNeedsDisplay()
        }
    }

    public var backgroundColor: Color? {
        get { storedStyle.backgroundColor }
        set {
            guard newValue != storedStyle.backgroundColor else { return }
            storedStyle.backgroundColor = newValue
            recordMutation(.style)
            setNeedsDisplay()
        }
    }

    /// The radius of each corner of this view's background, border, and
    /// clip. Corresponds to `CALayer.cornerRadius`, extended to CSS's four
    /// independent corners: assigning a number rounds every corner equally.
    public var cornerRadius: CornerRadius {
        get { storedStyle.cornerRadius }
        set {
            guard newValue != storedStyle.cornerRadius else { return }
            storedStyle.cornerRadius = newValue
            recordMutation(.style)
            setNeedsDisplay()
        }
    }

    /// The border drawn inside this view's bounds, each side with its own
    /// width and color, following `cornerRadius`.
    public var border: Border {
        get { storedStyle.border }
        set {
            guard newValue != storedStyle.border else { return }
            storedStyle.border = newValue
            recordMutation(.style)
            setNeedsDisplay()
        }
    }

    /// Drop shadow on this view's backing layer. Corresponds to `NSView.shadow`
    /// (composite NSShadow-style) — sets all four CALayer split shadow
    /// properties at once.
    public var shadow: Shadow {
        get { shadowOverride?.value ?? .none }
        set {
            guard newValue != shadow else { return }
            Override.store(newValue == .none ? nil : newValue, in: &shadowOverride)
            recordMutation(.style)
        }
    }

    /// Presentation metadata used when this view is materialized into an
    /// output-owned backing layer. Grouping role, action policy, and initial
    /// pose into one value keeps publication state snapshot-based instead of
    /// spreading lifecycle fields across the view.
    public var layerPresentation: ViewLayerPresentation {
        get { presentationOverride?.value ?? .default }
        set {
            guard newValue != layerPresentation else { return }
            Override.store(newValue == .default ? nil : newValue, in: &presentationOverride)
            recordMutation(.style)
        }
    }

    /// Chainable variant for inline configuration. Corresponds to SwiftUI's
    /// `.shadow(color:radius:x:y:)` modifier; returns `self` so the view
    /// can be passed to `addSubview` or held inline. Discardable result —
    /// the mutation is the point.
    @discardableResult
    public func shadow(
        color: Color = Color(0, 0, 0, 1),
        radius: Double,
        x: Double = 0,
        y: Double = 0,
        cornerRadius: Double = 0,
        opacity: Double = 1
    ) -> Self {
        shadow = Shadow(
            offsetX: x,
            offsetY: y,
            blurRadius: radius,
            cornerRadius: cornerRadius,
            opacity: opacity,
            color: color
        )
        return self
    }

    /// View-level snapshot of model properties. Subclasses with extra
    /// model state (e.g. `VisualEffectView` carrying a resolved
    /// `BackdropMaterial`) override to surface their additions.
    open var properties: ViewProperties {
        ViewProperties(frame: frame, isHidden: isHidden)
    }

    package var layerContent: ViewLayerContent {
        ViewLayerContent(
            recording: cachedRecording,
            presentation: layerPresentation,
            shadow: shadow == .none ? nil : shadow,
            external: externalLayerFrame
        )
    }

    /// The client surface this view's layer displays instead of its drawing;
    /// set only by `ExternalImageView`.
    final package var externalLayerFrame: ExternalLayerFrame? {
        get { extras?.externalLayerFrame }
        set { if newValue != nil || extras != nil { activeExtras.externalLayerFrame = newValue } }
    }

    // Preserve each child's identity and policy. Carry only the latest
    // generation up a shared path, even if the child was already dirty.
    private func recordDeliveredGeometry() {
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        defer { ViewLayoutDiagnostics.current.geometryEffects += start.duration(to: .now) }
        #endif
        let context = uiContext
        dirtyGenerations.geometry = context.recordGeometryWrite()
        context.invalidateAccessibility(id)
        if context.hasActionPolicy || hasMutationActionPolicies {
            recordActionPolicy(.geometry)
        }
        parentLink.borrow { $0.markDirtyChild(self) }
        if !context.frameRequestPending { context.requestFrame() }
        if context.hasActiveTextInput {
            invalidateActiveTextInputGeometry(in: context.deliveryWindow)
        }
    }

    // Only the parent's damage interval waits. Adjacent absolute writes
    // can share damage even when they moved by different amounts.
    struct TranslationRun {
        var start = 0
        var end = 0
    }

    func acceptTranslation(
        _ child: View, at index: Int, to target: Placed, run: inout TranslationRun
    ) -> Bool {
        let context = uiContext
        assert(type(of: child) == View.self && index >= 0)
        guard context.deferringLayoutChanges, context.frameRequestPending,
            !context.hasActiveTextInput,
            context.currentActionPolicy == .none, !child.hasMutationActionPolicies,
            child.storedFrame.width == target.width,
            child.storedFrame.height == target.height
        else { return false }
        let x = child.storedFrame.x
        let y = child.storedFrame.y
        guard target.x.isFinite, target.y.isFinite, x != target.x || y != target.y else {
            return false
        }
        if run.end != index { finishTranslations(&run) }
        if run.start == run.end { run.start = index }
        run.end = index + 1
        if x != target.x { child.storedFrame.x = target.x }
        if y != target.y { child.storedFrame.y = target.y }
        child.dirtyGenerations.geometry = context.recordGeometryWrite()
        context.invalidateAccessibility(child.id)
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.frameWrites += 1
        ViewLayoutDiagnostics.current.translatedFrames += 1
        ViewLayoutDiagnostics.current.directFrames += 1
        #endif
        return true
    }

    func finishTranslations(_ run: inout TranslationRun) {
        guard run.start < run.end else { return }
        let start = Int32(run.start)
        let end = Int32(run.end)
        if dirtyStart == dirtyEnd {
            dirtyStart = start
            dirtyEnd = end
        } else if start <= dirtyEnd && end >= dirtyStart {
            dirtyStart = min(start, dirtyStart)
            dirtyEnd = max(end, dirtyEnd)
        } else {
            for i in run.start..<run.end { markDirtyChild(childViews[i]) }
        }
        run.start = run.end
    }

    private func recordActionPolicy(_ domain: ViewDirtyDomain) {
        // ViewLayerDiff treats absence as .none. A later unanimated edit
        // must still cancel a policy recorded earlier in the transaction.
        let policy = uiContext.currentActionPolicy
        if policy == .none {
            if hasMutationActionPolicies {
                activeExtras.storedMutationActionPolicies.removeValue(forKey: domain)
            }
        } else {
            activeExtras.storedMutationActionPolicies[domain] = policy
        }
    }

    private func markDirtyChild(_ child: View) {
        let index = child.siblingIndex
        if index >= dirtyStart && index < dirtyEnd { return }
        if dirtyStart == dirtyEnd {
            dirtyStart = index
            dirtyEnd = index + 1
        } else if index == dirtyEnd {
            dirtyEnd += 1
        } else if index + 1 == dirtyStart {
            dirtyStart = index
        } else {
            guard child.dirtyGeneration <= dirtyChildrenSince else { return }
            child.dirtyGeneration = uiContext.latestGeneration
            dirtyOthers.append(index)
        }
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.dirtyChildInsertions += 1
        #endif
    }

    func clearDirtyChildren() {
        uiContext.observeGenerations()
        discardDirtyChildren()
    }

    func discardDirtyChildren() {
        dirtyStart = 0
        dirtyEnd = 0
        if !dirtyOthers.isEmpty { dirtyOthers.removeAll(keepingCapacity: true) }
        dirtyChildrenSince = uiContext.latestGeneration
    }

    // Sparse positions may overlap a delivery interval that grew later.
    // Reserve for both without a second pass to find that overlap.
    final var pendingChildCapacity: Int {
        Int(dirtyEnd - dirtyStart) + dirtyOthers.count
    }

    // Append in reverse native order for the publisher's traversal stack.
    // The run may since have grown over some of the others.
    func visitDirtyChildren(scratch: inout [Int], _ visit: (Int, View) -> Void) {
        let start = Int(dirtyStart)
        let end = Int(dirtyEnd)
        scratch.removeAll(keepingCapacity: true)
        for other in dirtyOthers {
            let index = Int(other)
            if index < start || index >= end { scratch.append(index) }
        }
        scratch.sort()
        while let index = scratch.last, index >= end {
            visit(index, childViews[index])
            scratch.removeLast()
        }
        for index in (start..<end).reversed() { visit(index, childViews[index]) }
        for index in scratch.reversed() { visit(index, childViews[index]) }
    }

    func propagateGeometry(_ generation: UInt64) {
        if subtreeGenerations.geometry > uiContext.observedGenerations { return }
        subtreeGenerations.geometry = generation
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.ancestorMarks += 1
        #endif
        markAncestors(.geometry, generation)
    }

    /// Tell every ancestor that something below it changed. An ancestor
    /// marked since anyone last read a summary already differs from what they
    /// read, and so does everything above it. A moved subtree keeps its marks:
    /// its new parent records a structure change, which visits every child.
    private func markAncestors(_ domain: ViewDirtyDomain, _ generation: UInt64) {
        let observed = uiContext.observedGenerations
        var branch = ViewLink(self)
        var link = parentLink
        while let next = link.borrow({ current -> ViewLink? in
            branch.borrow { current.markDirtyChild($0) }
            guard current.subtreeGenerations[domain] <= observed else { return nil }
            current.subtreeGenerations[domain] = generation
            #if LAYOUT_DIAGNOSTICS
            ViewLayoutDiagnostics.current.ancestorMarks += 1
            #endif
            branch = link
            return current.parentLink
        }), let next {
            link = next
        }
    }

    @discardableResult
    package func recordMutation(_ domain: ViewDirtyDomain) -> UInt64 {
        if domain == .structure {
            discardDirtyChildren()
        }
        if domain == .geometry { uiContext.flushGeometry() }
        let generation = uiContext.allocateGeneration()
        uiContext.requestFrame()
        dirtyGenerations[domain] = generation
        switch domain {
        case .accessibility, .geometry, .structure, .transform, .scrolling, .visibility:
            uiContext.invalidateAccessibility(id)
        case .content, .style, .animation: break
        }
        if domain != .accessibility {
            recordActionPolicy(domain)
        }
        markAncestors(domain, generation)
        if uiContext.hasActiveTextInput {
            switch domain {
            case .geometry, .scrolling, .transform, .structure:
                invalidateActiveTextInputGeometry(in: window)
            default: break
            }
        }
        return generation
    }

    private func invalidateActiveTextInputGeometry(in window: Window?) {
        guard let window,
            let activeClient = window.textInputContext.activeClient,
            let activeView = activeClient as? View,
            activeView === self || activeView.isDescendant(of: self)
        else { return }
        window.textInputContext.invalidateState(for: activeClient)
    }

    public var stableHandle: Handle {
        Handle(view: self)
    }

    public var accessibilityValue: String? {
        get { storedAccessibilityProperties.value }
        set {
            guard newValue != storedAccessibilityProperties.value else {
                return
            }
            storedAccessibilityProperties.value = newValue
            recordMutation(.accessibility)
        }
    }

    // MARK: - Focus traversal

    /// Backs `isTabStop`. `nil` means "follow `acceptsFirstResponder`", so a
    /// control is in the tab order without being told to be, and a view that
    /// opts out stays opted out even if it later accepts first responder.
    var explicitTabStop: Bool?

    /// Exclude this view and everything under it from the tab order.
    ///
    /// One flag on a container rather than a flag on each descendant: a hidden
    /// panel, a collapsed section, or a disabled group leaves the order as a
    /// unit and rejoins it as a unit.
    public var excludesSubtreeFromTabOrder: Bool = false

    /// A stable identity for focus, surviving a subtree rebuild.
    ///
    /// Without this, focus is a reference to a view that a rebuild replaces —
    /// so typing in a search field that rebuilds its results would drop focus on
    /// every keystroke. With it, focus is restored by name to whatever view now
    /// occupies that role.
    public var focusKey: String? {
        get { extras?.focusKey }
        set { if newValue != nil || extras != nil { activeExtras.focusKey = newValue } }
    }

    /// Marks a subtree as a focus group or modal focus boundary.
    public var focusScopeBehavior: FocusScopeBehavior = .none

    public var isFocused: Bool {
        window?.firstResponder === self
    }

    /// Called exactly once when this view gains or loses first-responder focus.
    open func focusStateDidChange() {
        recordMutation(.accessibility)
        setNeedsDisplay()
    }

    struct StyleInputs: Equatable {
        let style: ViewStyle
        let size: Size
    }
    var styleVisual: GraphicsContext.Visual<StyleInputs>?

    /// A closed control can supply the entire unstyled recording. Custom
    /// drawing always gets a fresh context, including its focus pass.
    func unstyledAppearance() -> PaintAppearance? { nil }

    /// Compare custom drawings before hashing or allocating a new appearance.
    final func recordDisplay() -> PaintAppearance? {
        if styleOverride == nil {
            styleVisual = nil
            if let appearance = unstyledAppearance() {
                if appearance === cachedAppearance || appearance.recording == cachedRecording {
                    return nil
                }
                return appearance
            }
        }
        let context = GraphicsContext(textSystem: uiContext.services.textSystem)
        if var style = styleOverride?.value {
            if style.border.isEmpty { style.cornerRadius = .zero }
            if style.backgroundColor != nil || !style.border.isEmpty {
                let bounds = self.bounds
                context.retain(&styleVisual, StyleInputs(style: style, size: bounds.size)) {
                    style.draw(in: $0, bounds: bounds)
                }
            } else {
                styleVisual = nil
            }
        }
        draw(in: context)
        drawFocusRing(in: context)
        let drawing = context.recording
        if drawing == cachedRecording { return nil }
        if drawing.isEmpty { return .empty }
        return PaintAppearance(drawing, width: Float(frame.width), height: Float(frame.height))
    }

    struct RingInputs: Equatable {
        let size: Size
        let radii: CornerRadius
        let color: Color
    }
    private final var ringVisual: GraphicsContext.Visual<RingInputs>? {
        get { extras?.ringVisual }
        _modify { yield &activeExtras.ringVisual }
    }

    /// Whether the standard ring is added after this view draws.
    open var drawsFocusRing: Bool { acceptsFirstResponder }

    open func drawFocusRing(in context: GraphicsContext) {
        guard isFocused, drawsFocusRing,
            bounds.size.width > 0, bounds.size.height > 0
        else { return }
        let inputs = RingInputs(
            size: bounds.size, radii: cornerRadius, color: resolve(.role(.primary)))
        context.retain(&ringVisual, inputs) { context in
            let outline = Rect(
                x: 1,
                y: 1,
                width: max(0, bounds.size.width - 2),
                height: max(0, bounds.size.height - 2))
            let radii = cornerRadius.map { max(2, $0) }
            if radii.isUniform {
                context.strokeRect(
                    outline, color: inputs.color, cornerRadius: radii.topLeft, width: 2)
                return
            }
            var path = Path()
            path.addRoundedRect(outline, radii: radii)
            context.strokeColor = inputs.color
            context.lineWidth = 2
            context.stroke(path)
        }
    }

    // MARK: - Tracking

    /// This view's tracking areas, in the order added.
    public var trackingAreas: [TrackingArea] { extras?.trackingAreas ?? [] }

    /// Called when `isHovered` flips. The hook a view overrides to restyle,
    /// rather than watching enter/exit events.
    open func hoverStateDidChange() {
        setNeedsDisplay()
    }

    public func addTrackingArea(_ area: TrackingArea) {
        area.attach(to: self)
        activeExtras.trackingAreas.append(area)
    }

    public func removeTrackingArea(_ area: TrackingArea) {
        extras?.trackingAreas.removeAll { $0 === area }
        if trackingAreas.isEmpty { isHovered = false }
    }

    /// Add a whole-bounds tracking area, the common case. Returns it so a caller
    /// that wants to adjust or remove it later can hold on.
    @discardableResult
    public func addTracking(
        cursor: Cursor? = nil,
        toolTip: String? = nil,
        toolTipProvider: (() -> String?)? = nil
    ) -> TrackingArea {
        let area = TrackingArea(
            cursor: cursor, toolTip: toolTip, toolTipProvider: toolTipProvider)
        addTrackingArea(area)
        return area
    }

    /// The frontmost tracking area containing `point`, in this view's bounds
    /// coordinates. Later areas win, matching subview order: the most recently
    /// added is the most specific.
    public func trackingArea(at point: Point) -> TrackingArea? {
        trackingAreas.last { $0.contains(point, in: self) }
    }

    /// Whether this view and its subtree participate in semantic hit testing.
    ///
    /// Drag previews disable this while remaining visible, so they cannot
    /// become their own drop target.
    public var isHitTestingEnabled: Bool {
        get { storedIsHitTestingEnabled }
        set { storedIsHitTestingEnabled = newValue }
    }

    /// Environment domains this view consumes.
    open var environmentDependencies: UIEnvironmentChanges {
        [.appearance, .increasedContrast]
    }

    open func environmentDidChange(_ changes: UIEnvironmentChanges) {
        if changes.contains(.appearance)
            || changes.contains(.increasedContrast)
        {
            viewDidChangeEffectiveAppearance()
        }
    }

    open func viewDidChangeEffectiveAppearance() {
        setNeedsDisplay()
    }

    open func viewDidChangeBackingScaleFactor() {
        setNeedsDisplay()
    }

    /// This view's natural unconstrained size. Reading it is side-effect free.
    open var intrinsicContentSize: Size { .zero }

    /// Measures a styled hierarchy or a manual view without publishing geometry.
    open func measure(_ constraints: LayoutConstraints) -> Size {
        if usesLayoutSolver {
            return measureLayout(constraints)
        }
        let intrinsic = intrinsicContentSize
        if childSlot.participates, intrinsic == .zero, let explicitSize {
            return constraints.constrain(explicitSize)
        }
        return constraints.constrain(intrinsic)
    }

    /// Assigns a local frame. The enclosing layout pass settles nested participants.
    open func arrange(in rect: Rect) {
        if uiContext.arrangingViewID == id {
            commitFrame(rect, fromArrange: true)
        } else if frame != rect {
            frame = rect
        }
        if !uiContext.deferringLayoutChanges { layoutIfNeeded() }
    }

    /// Custom views can depend on their own intrinsic size in layout().
    var needsLocalLayoutForIntrinsicSize: Bool { true }

    /// Invalidates measurement and schedules the layout that consumes it.
    open func invalidateIntrinsicContentSize() {
        if uiContext.deferringLayoutChanges {
            uiContext.layoutEdits.append { self.invalidateIntrinsicContentSize() }
            return
        }
        let notifyParent = parentUsesIntrinsicSize || childSlot != .ordinary
        let schedule = notifyParent || needsLocalLayoutForIntrinsicSize
        invalidateLayout(.content, schedule: schedule)
        guard schedule else { return }
        intrinsicContentSizeNeedsUpdate = true
        setNeedsLayout()
        if notifyParent { parentView?.setNeedsLayout() }
        if childSlot.participates { layoutRoot.parentView?.setNeedsLayout() }
    }

    open func setNeedsLayout() {
        guard !layoutNeedsUpdate else { return }
        layoutNeedsUpdate = true
        if !uiContext.frameRequestPending { uiContext.requestFrame() }
        if !subtreeLayoutNeedsUpdate { parentLink.borrow { $0.scheduleLayoutChild(self) } }
    }

    open func setNeedsDisplay() {
        setNeedsDisplay(bounds)
    }

    open func setNeedsDisplay(_ rect: Rect) {
        invalidateDisplay(rect)
    }

    /// Positions subviews using retained state. Use `ViewPropertyUpdating` for model reads.
    open func layout() {}

    /// The part of this view, in its own coordinates, whose content is ready
    /// to show, or `nil` when all of it is, as for an ordinary view.
    ///
    /// A scroll view's document that creates its content as it is needed sets
    /// this, first to `.zero`. The scroll view then keeps the visible area
    /// prepared, and prepares further around it and ahead of a motion, a step
    /// at a time. Scrolling never shows what lies outside this rectangle.
    /// Assign the visible rectangle to discard the rest and have it prepared
    /// again.
    public final var preparedContentRect: Rect? {
        get { extras?.preparedContentRect }
        set {
            guard newValue != extras?.preparedContentRect else { return }
            activeExtras.preparedContentRect = newValue
            (superview?.superview as? ScrollView)?.preparedContentDidChange(of: self)
        }
    }

    /// Make the content in `rect` ready to show, and release what lies
    /// outside it.
    ///
    /// `rect` always includes the visible area and usually most of what is
    /// prepared already. An override creates what is missing and calls
    /// `super`, passing a larger rectangle if its content reaches past `rect`.
    /// Leaving the prepared rectangle as it was stops preparation until the
    /// next scroll.
    open func prepareContent(in rect: Rect) {
        preparedContentRect = rect
    }

    /// Records content using retained state. Use `ViewPropertyUpdating` for model reads.
    open func draw(in context: GraphicsContext) {
        _ = context
    }

    open override var nextResponder: Responder? {
        get {
            parentView
                ?? owningViewController
                ?? parentWindow
                ?? explicitNextResponder
        }
        set { setExplicitNextResponder(newValue) }
    }

    open func hitTest(_ point: Point) -> View? {
        semanticHitTest(point)
    }

    /// Whether `recognizer`, attached to this view or to one it is in, may
    /// recognize a gesture that landed on this view or inside it.
    ///
    /// Asked of each view from the one the input landed on out to the
    /// recognizer's. A view overrides it to keep a gesture for itself, the way
    /// a control keeps taps from the views around it. The default is `true`.
    /// Corresponds to `UIView.gestureRecognizerShouldBegin(_:)`.
    open func gestureRecognizerShouldBegin(_ recognizer: GestureRecognizer) -> Bool { true }

    /// The drag that starts at `point`, if one can.
    func dragSource(at point: Point) -> DragSourceConfiguration? { storedDragSource }

    /// Whether pressing and moving can start a drag from this view.
    var offersDrags: Bool { storedDragSource != nil }

}
