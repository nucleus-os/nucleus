package import Layers
public import NucleusGeometry
public import NucleusComposition
public import NucleusGraphics

@MainActor
open class View: Responder, Accessible, ~Sendable {
    public let id: ViewID
    public let accessibilityID: AccessibilityID
    public let uiContext: UIContext
    private var environmentIndex = -1
    /// Distinguish work for an earlier attachment of the same view.
    var attachmentGeneration: UInt64 = 0
    package let semanticLayerKind: Layers.LayerKind
    package var semanticBackdropMaterial: BackdropMaterial
    private var parentLink = ViewLink(nil)
    package final var parentView: View? {
        get { parentLink.view }
        set {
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
    final var childSlot: ChildSlot {
        get { layoutSchedule.slot }
        set { layoutSchedule.slot = newValue }
    }
    package weak var parentWindow: Window?
    package weak var owningViewController: ViewController?
    package final var childViews: [View]
    final var childViewIndices: [ViewID: Int]
    private var dirtyChildViewIDs = Set<ViewID>()
    // Native indices are valid until a structure mutation, which makes
    // the publisher visit every child. Disjoint edits keep their IDs.
    private var geometryStart: Int32 = 0
    private var geometryEnd: Int32 = 0
    package var intrinsicContentSizeNeedsUpdate: Bool
    final var layoutSchedule = LayoutSchedule()
    package final var layoutNeedsUpdate: Bool {
        get { layoutSchedule.needsLayout }
        set { layoutSchedule.needsLayout = newValue }
    }
    package var displayNeedsUpdate: Bool
    /// Whether some descendant needs layout, even if this view does not. Without
    /// it `layoutIfNeeded` has to walk every view on every pass to find out.
    package final var subtreeLayoutNeedsUpdate: Bool { layoutSchedule.hasPendingChildren }
    package var subtreeDisplayNeedsUpdate: Bool
    package var cachedRecording: PaintRecording
    // Full invalidations (including every initial resize) need no rectangles.
    // A pending partial repaint and the last recording's damage can coexist.
    private final class PartialDamage {
        var cached: Rect?
        var pending: Rect?
    }
    private var fullDisplayDamage = false
    private var partialDamage: PartialDamage?
    var cachedPaintDamage: Rect? { partialDamage?.cached }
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

    func finishPaint(_ recording: PaintRecording, damage: Rect?) {
        if recording != cachedRecording {
            cachedRecording = recording
            // A nested display during draw may have cleared the previous damage.
            if damage != nil && partialDamage == nil { partialDamage = PartialDamage() }
            partialDamage?.cached = damage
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
    private var paletteOverride: Override<Palette>?
    private var styleOverride: Override<ViewStyle>?
    private var transformOverride: Override<Transform>?
    private var presentationOverride: Override<ViewLayerPresentation>?
    private var shadowOverride: Override<Shadow>?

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
    private var accessibilityStorage: AccessibilityStorage?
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
    package final var storedMutationActionPolicies: [ViewDirtyDomain: ActionPolicy]
    private final class Interaction {
        var menu: (@MainActor () -> Menu)?
        var source: DragSourceConfiguration?
        var destination: DropDestinationConfiguration?
    }
    private var interaction: Interaction?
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
    package var storedDropDestinationGeneration: UInt64
    final class Animations {
        var requests: [LayerAnimationKeyPath: ViewAnimationRequest] = [:]
        var handles: [UInt64: AnimationHandle] = [:]
        var current: [LayerAnimationKeyPath: UInt64] = [:]
    }
    var animations: Animations?
    var activeAnimations: Animations {
        if let animations { return animations }
        let state = Animations()
        animations = state
        return state
    }
    package var ownedObservationTokens: [ObjectIdentifier: RetainedObservationToken]
    package var storedFadeTargetOpacity: Double?
    package final var dirtyGenerations: ViewDirtyGenerations
    private var subtreeGenerations = ViewDirtyGenerations()
    package var subtreeDirtyGenerations: ViewDirtyGenerations {
        // A callback may query accessibility or publish during arrangement.
        uiContext.flushGeometry()
        uiContext.observeStructure()
        return subtreeGenerations
    }

    private var storedFrame: Rect
    private var storedIsHidden: Bool
    private var storedAlphaValue: Double
    private var storedBoundsOrigin: Point
    private var storedClipsToBounds: Bool
    private var storedIsHitTestingEnabled: Bool
    var authoredLayout = LayoutRules.Authored.initial
    final var layoutAttachment: LayoutAttachment?
    final var detachedLayout: DetachedLayout?
    var measuringLayout = false
    // Conformance is a property of the concrete view, independent of
    // membership and offers. Never cache the provider or its metrics here.
    private var lacksLayoutBaselines = false
    final var layoutBaselineProvider: (any LayoutBaselineProviding)? {
        if lacksLayoutBaselines { return nil }
        let provider = self as? any LayoutBaselineProviding
        if provider == nil { lacksLayoutBaselines = true }
        return provider
    }
    final var layoutMemberCount = 0
    final var layoutRevision: UInt64 = 0
    final var layoutUsesNativePrefix = true
    var explicitSize: Size?
    var removalTransaction: LayoutRemovalTransaction?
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
        self.semanticBackdropMaterial = .none
        self.childViews = []
        self.childViewIndices = [:]
        self.intrinsicContentSizeNeedsUpdate = false
        self.displayNeedsUpdate = true
        self.subtreeDisplayNeedsUpdate = true
        self.cachedRecording = PaintRecording()
        self.storedMutationActionPolicies = [:]
        self.storedDropDestinationGeneration = 1
        self.ownedObservationTokens = [:]
        self.storedFadeTargetOpacity = nil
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
        self.semanticBackdropMaterial = layerDescriptor.backdropMaterial
        self.childViews = []
        self.childViewIndices = [:]
        self.intrinsicContentSizeNeedsUpdate = false
        self.displayNeedsUpdate = true
        self.subtreeDisplayNeedsUpdate = true
        self.cachedRecording = PaintRecording()
        self.storedMutationActionPolicies = [:]
        self.storedDropDestinationGeneration = 1
        self.ownedObservationTokens = [:]
        self.storedFadeTargetOpacity = nil
        self.dirtyGenerations = ViewDirtyGenerations()
        self.storedFrame = layerDescriptor.frame
        self.storedIsHidden = layerDescriptor.isHidden
        self.storedAlphaValue = layerDescriptor.opacity
        self.storedBoundsOrigin = .zero
        self.storedClipsToBounds = false
        if layerDescriptor.shadow != .none { shadowOverride = Override(layerDescriptor.shadow) }
        self.storedIsHitTestingEnabled = true
        super.init()
        environmentIndex = uiContext.registerEnvironmentConsumer(self)
    }

    // Every public subclass declares `isolated deinit {}`, even an empty one:
    // Swift 6.4 prints an inherited isolated deinit as nonisolated in the
    // module interface, which then fails verification. The declaration
    // changes nothing at runtime, since an override must keep the isolation.
    isolated deinit {
        removalTransaction?.cancel()
        cancelOwnedObservations()
        uiContext.unregisterEnvironmentConsumer(environmentIndex)
        uiContext.cancelAnimations(owner: self)
        uiContext.cancelFrameCallbacks(owner: self)
        cancelOwnedAnimationHandles()
        // The links already read as nil. Drop them so a surviving child
        // does not keep this view's memory.
        for child in childViews { child.parentLink = ViewLink(nil) }
        if let attachment = layoutAttachment {
            #if LAYOUT_PHASES
            let start = ContinuousClock.now
            defer { ViewLayoutDiagnostics.current.retiring += start.duration(to: .now) }
            #endif
            attachment.store.remove(attachment.token)
            for child in childViews where child.childSlot.participates {
                child.childSlot = .ordinary
                if child.layoutMemberCount > 0 { child.layoutNeedsUpdate = true }
            }
        }
    }

    public func addSubview(_ child: View) {
        insertSubview(child, at: childViews.count)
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
        let currentIndex = owner === self ? indexOfChild(child.id) : nil
        let finalCount =
            childViews.count
            - (currentIndex == nil ? 0 : 1)
        guard (0...childViews.count).contains(requestedIndex) else { return }
        let index = min(requestedIndex, finalCount)
        if currentIndex == index {
            return
        }
        if let currentIndex {
            childViews.remove(at: currentIndex)
            childViews.insert(child, at: index)
            reindexChildren(startingAt: min(currentIndex, index), through: max(currentIndex, index))
            layoutMembershipChanged(
                from: min(currentIndex, index),
                keepingLast: childViews.count - max(currentIndex, index) - 1)
            markSubtreeNeedsDisplay()
            recordMutation(.structure)
            return
        }

        // A detached view and its new parent share a UI context. Without
        // overrides, attachment cannot change the environment it resolves.
        let attached =
            owner != nil || child.parentWindow != nil || child.owningViewController != nil
        let compareAppearance = hasAppearanceOverrides || attached
        let previous = compareAppearance ? (child.effectiveAppearance, child.effectivePalette) : nil
        if attached { child.detachFromSwiftTree() }
        if index == childViews.endIndex {
            appendNativeChild(child)
        } else {
            childViews.insert(child, at: index)
            reindexChildren(startingAt: index)
        }
        child.parentView = self
        if index + 1 < childViews.count, layoutMemberCount > 0 {
            layoutAttachment!.store.updateChildren(of: self)
        }
        // Controls can resolve their colors before entering the hierarchy.
        if let (appearance, palette) = previous,
            appearance != child.effectiveAppearance || palette != child.effectivePalette
        {
            child.notifyEffectiveAppearanceChanged()
        }
        // The new child carries its own dirty state; the ancestors that will run
        // the next pass have to learn there is now work under them.
        if child.layoutNeedsUpdate || child.subtreeLayoutNeedsUpdate {
            scheduleLayoutChild(child.id)
        }
        markSubtreeNeedsDisplay()
        recordMutation(.structure)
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
        let removedIDs = Set(
            children.lazy.compactMap { child in
                child.parentView === self ? child.id : nil
            })
        guard !removedIDs.isEmpty else { return }

        // Detachment callbacks can observe earlier removals before the
        // retained array replaces the original native order.
        if childViewIndices.isEmpty { reindexChildren(startingAt: 0) }

        var retained: [View] = []
        var firstRemoval = childViews.count
        var tail = 0
        retained.reserveCapacity(childViews.count - removedIDs.count)
        for child in childViews {
            guard removedIDs.contains(child.id) else {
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
            childViewIndices[child.id] = nil
        }
        childViews = retained
        childViewIndices.removeAll(keepingCapacity: retained.count >= childViewIndices.capacity / 4)
        reindexChildren(startingAt: 0)
        layoutMembershipChanged(from: firstRemoval, keepingLast: tail)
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
        switch storedFrame.commit(rect) {
        case .invalid:
            preconditionFailure("a view frame must be finite with nonnegative dimensions")
        case .unchanged: return
        case .translated: sizeChanged = false
        case .resized: sizeChanged = true
        }
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.frameWrites += 1
        if !sizeChanged { ViewLayoutDiagnostics.current.translatedFrames += 1 }
        #endif
        // Overrides and animated removals may assign through the setter.
        // Only a resize outside arrangement changes the explicit size.
        if sizeChanged && !fromArrange && uiContext.arrangingViewID != id {
            assignExplicitSize(rect)
        }
        if let parent = uiContext.deliveryParent(for: id) {
            recordDeliveredGeometry(parent)
        } else {
            recordMutation(.geometry)
        }
        if sizeChanged {
            setNeedsLayout()
            setNeedsDisplay()
        }
    }

    // Keep Size metadata and the invalidation walk off the arrangement path.
    @inline(never)
    private func assignExplicitSize(_ rect: borrowing Rect) {
        explicitSize = rect.size
        if childSlot.participates { invalidateLayout(.assignment) }
    }

    /// Hides and collapses a layout member. Use `layoutStyle.visibility` to reserve space.
    public var isHidden: Bool {
        get { storedIsHidden || authoredLayout.rules.visibility != .visible }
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
            damage: cachedPaintDamage,
            presentation: layerPresentation,
            shadow: shadow == .none ? nil : shadow,
            external: externalLayerFrame
        )
    }

    /// The client surface this view's layer displays instead of its drawing;
    /// set only by `ExternalImageView`.
    package var externalLayerFrame: ExternalLayerFrame?

    // Preserve each child's identity and policy. Carry only the latest
    // generation up a shared path, even if the child was already dirty.
    private func recordDeliveredGeometry(_ parent: View) {
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        defer { ViewLayoutDiagnostics.current.geometryEffects += start.duration(to: .now) }
        #endif
        let context = uiContext
        dirtyGenerations.geometry = context.recordGeometryWrite()
        if context.hasActionPolicy || !storedMutationActionPolicies.isEmpty {
            recordActionPolicy(.geometry)
        }
        parent.markDeliveredChild(id, at: context.deliveryIndex)
        if !context.frameRequestPending { context.requestFrame() }
        invalidateActiveTextInputGeometry(in: context.deliveryWindow)
    }

    // Only the parent's damage interval waits. Adjacent absolute writes
    // can share damage even when they moved by different amounts.
    struct TranslationRun {
        var start = 0
        var end = 0
    }

    func acceptTranslation(
        _ child: View, at index: Int, to target: LayoutFrame, run: inout TranslationRun
    ) -> Bool {
        let context = uiContext
        assert(type(of: child) == View.self && index >= 0)
        guard context.deferringLayoutChanges, context.frameRequestPending,
            context.deliveryWindow?.textInputContext.activeClient == nil,
            context.currentActionPolicy == .none, child.storedMutationActionPolicies.isEmpty,
            child.storedFrame.width == target.size.width,
            child.storedFrame.height == target.size.height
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
        #if LAYOUT_DIAGNOSTICS
        for i in run.start..<run.end where !dirtyChildViewIDs.contains(childViews[i].id) {
            if i < geometryStart || i >= geometryEnd {
                ViewLayoutDiagnostics.current.dirtyChildInsertions += 1
            }
        }
        #endif
        if geometryStart == geometryEnd {
            geometryStart = start
            geometryEnd = end
        } else if start <= geometryEnd && end >= geometryStart {
            geometryStart = min(start, geometryStart)
            geometryEnd = max(end, geometryEnd)
        } else {
            for i in run.start..<run.end { dirtyChildViewIDs.insert(childViews[i].id) }
        }
        run.start = run.end
    }

    private func recordActionPolicy(_ domain: ViewDirtyDomain) {
        // ViewLayerDiff treats absence as .none. A later unanimated edit
        // must still cancel a policy recorded earlier in the transaction.
        let policy = uiContext.currentActionPolicy
        if policy == .none {
            if !storedMutationActionPolicies.isEmpty {
                storedMutationActionPolicies.removeValue(forKey: domain)
            }
        } else {
            storedMutationActionPolicies[domain] = policy
        }
    }

    private func markDirtyChild(_ child: ViewID) {
        #if LAYOUT_DIAGNOSTICS
        if dirtyChildViewIDs.insert(child).inserted {
            ViewLayoutDiagnostics.current.dirtyChildInsertions += 1
        }
        #else
        dirtyChildViewIDs.insert(child)
        #endif
    }

    private func markDeliveredChild(_ child: ViewID, at index: Int) {
        guard index >= 0 else { return markDirtyChild(child) }
        let ordinal = Int32(index)
        if geometryStart == geometryEnd {
            geometryStart = ordinal
            geometryEnd = ordinal + 1
        } else if ordinal == geometryEnd {
            geometryEnd += 1
        } else if ordinal + 1 == geometryStart {
            geometryStart = ordinal
        } else if ordinal < geometryStart || ordinal >= geometryEnd {
            return markDirtyChild(child)
        } else {
            return
        }
        #if LAYOUT_DIAGNOSTICS
        if !dirtyChildViewIDs.contains(child) {
            ViewLayoutDiagnostics.current.dirtyChildInsertions += 1
        }
        #endif
    }

    func clearDirtyChildren() {
        uiContext.observeStructure()
        geometryEnd = 0
        geometryStart = 0
        dirtyChildViewIDs.removeAll(keepingCapacity: true)
    }

    // Append in reverse native order for the publisher's traversal stack.
    // Only sparse edits need an index lookup and sort. A child can also
    // be dirty for a non-geometry domain, so exclude overlaps.
    func visitDirtyChildren(scratch: inout [Int], _ visit: (Int, View) -> Void) {
        let start = Int(geometryStart)
        let end = Int(geometryEnd)
        scratch.removeAll(keepingCapacity: true)
        for id in dirtyChildViewIDs {
            if let index = indexOfChild(id), index < start || index >= end {
                scratch.append(index)
            }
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
        var current = self
        while true {
            current.subtreeGenerations.geometry = generation
            #if LAYOUT_DIAGNOSTICS
            ViewLayoutDiagnostics.current.ancestorMarks += 1
            #endif
            guard let parent = current.parentView else { return }
            parent.markDirtyChild(current.id)
            current = parent
        }
    }

    @discardableResult
    package func recordMutation(_ domain: ViewDirtyDomain) -> UInt64 {
        let previousStructure = dirtyGenerations.structure
        if domain == .structure {
            geometryStart = 0
            geometryEnd = 0
        }
        if domain == .geometry { uiContext.flushGeometry() }
        let generation = uiContext.allocateGeneration()
        uiContext.requestFrame()
        dirtyGenerations[domain] = generation
        if domain != .accessibility {
            recordActionPolicy(domain)
        }
        // During detached construction the first edit already marked the
        // path. A read ends that interval. Reparenting dirties the new
        // parent itself, and attached windows always get input updates.
        if domain == .structure, previousStructure > uiContext.observedStructureThrough,
            let store = layoutAttachment?.store, !store.hasQueries,
            let root = store.root, root.parentView == nil, root.parentWindow == nil
        {
            return generation
        }
        var branch = self
        var ancestor = parentView
        while let current = ancestor {
            current.subtreeGenerations[domain] = generation
            #if LAYOUT_DIAGNOSTICS
            ViewLayoutDiagnostics.current.ancestorMarks += 1
            #endif
            current.markDirtyChild(branch.id)
            branch = current
            ancestor = current.parentView
        }
        if domain == .geometry
            || domain == .scrolling
            || domain == .transform
            || domain == .structure
        {
            // The dirty walk already reached the root, the only view attached to a window.
            invalidateActiveTextInputGeometry(in: branch.parentWindow)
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
    public var focusKey: String?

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

    struct RingInputs: Equatable {
        let size: Size
        let radii: CornerRadius
        let color: Color
    }
    var ringVisual: GraphicsContext.Visual<RingInputs>?

    /// Whether the standard ring is added after this view draws.
    open var drawsFocusRing: Bool { acceptsFirstResponder }

    open func drawFocusRing(in context: GraphicsContext) {
        guard isFocused, drawsFocusRing,
            bounds.size.width > 0, bounds.size.height > 0
        else { return }
        let inputs = RingInputs(
            size: bounds.size, radii: cornerRadius, color: resolve(.role(.primary)))
        context.retain(&ringVisual, inputs) { context in
            var path = Path()
            path.addRoundedRect(
                Rect(
                    x: 1,
                    y: 1,
                    width: max(0, bounds.size.width - 2),
                    height: max(0, bounds.size.height - 2)),
                radii: cornerRadius.map { max(2, $0) })
            context.strokeColor = inputs.color
            context.lineWidth = 2
            context.stroke(path)
        }
    }

    // MARK: - Tracking

    /// This view's tracking areas, in the order added.
    public private(set) var trackingAreas: [TrackingArea] = []

    /// Whether the pointer is currently inside one of this view's tracking
    /// areas. Maintained by the scene, which is the only thing that can know the
    /// pointer left for a sibling.
    public internal(set) var isHovered: Bool = false {
        didSet {
            guard isHovered != oldValue else { return }
            hoverStateDidChange()
        }
    }

    /// Called when `isHovered` flips. The hook a view overrides to restyle,
    /// rather than watching enter/exit events.
    open func hoverStateDidChange() {
        setNeedsDisplay()
    }

    public func addTrackingArea(_ area: TrackingArea) {
        area.attach(to: self)
        trackingAreas.append(area)
    }

    public func removeTrackingArea(_ area: TrackingArea) {
        trackingAreas.removeAll { $0 === area }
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
        if layoutMemberCount > 0 {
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

    /// Invalidates measurement and the ancestor path that depends on it.
    open func invalidateIntrinsicContentSize() {
        if uiContext.deferringLayoutChanges {
            uiContext.layoutEdits.append { self.invalidateIntrinsicContentSize() }
            return
        }
        invalidateLayout(.intrinsic)
        intrinsicContentSizeNeedsUpdate = true
        setNeedsLayout()
        parentView?.setNeedsLayout()
    }

    open func setNeedsLayout() {
        guard !layoutNeedsUpdate else { return }
        layoutNeedsUpdate = true
        if !uiContext.frameRequestPending { uiContext.requestFrame() }
        if !subtreeLayoutNeedsUpdate { invalidationParent?.scheduleLayoutChild(id) }
    }

    // The delivery transaction already holds this parent strongly.
    // Other views invalidated by a callback must follow their own link.
    var invalidationParent: View? {
        uiContext.deliveryParent(for: id) ?? parentView
    }

    open func setNeedsDisplay() {
        setNeedsDisplay(bounds)
    }

    open func setNeedsDisplay(_ rect: Rect) {
        invalidateDisplay(rect)
    }

    open func layout() {}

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

    /// Whether this view takes a pointer or touch sequence that one of its
    /// descendants captured, the way a scroll view takes a drag that began
    /// on a button inside it.
    ///
    /// The scene asks the capturing view's ancestors, nearest first, with
    /// every move of the sequence before delivering it. `event` and `start`,
    /// where the sequence began, are in this view's coordinates. When a view
    /// returns `true`, the capturing view receives a cancellation, and this
    /// view receives `event` and the rest of the sequence. The default
    /// returns `false`.
    open func shouldTakeCapturedSequence(_ event: Event, startedAt start: Point) -> Bool {
        false
    }

}
