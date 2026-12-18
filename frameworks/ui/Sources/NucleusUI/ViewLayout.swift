import NucleusGeometry

extension LayoutStyle {
    static var viewDefault: Self {
        var style = LayoutStyle()
        style.shrink = 1
        return style
    }
}

extension LayoutConstraints {
    var proposal: LayoutProposal {
        LayoutProposal(
            width: LayoutAxis(minimum: minWidth, available: .limited(maxWidth)),
            height: LayoutAxis(minimum: minHeight, available: .limited(maxHeight)))
    }

    init(_ offer: LayoutProposal) {
        func maximum(_ axis: LayoutAxis) -> Double {
            if let fixed = axis.definite { return fixed }
            if case .limited(let limit) = axis.available { return limit }
            if axis.available == .minContent { return axis.minimum }
            return .infinity
        }
        self.init(
            minWidth: offer.width.definite ?? offer.width.minimum, maxWidth: maximum(offer.width),
            minHeight: offer.height.definite ?? offer.height.minimum,
            maxHeight: maximum(offer.height))
    }
}

extension View {
    var layoutChildCount: Int {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.countReads += 1
        #endif
        return layoutMemberCount
    }

    func layoutChild(at index: Int) -> View {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.childReads += 1
        #endif
        if layoutUsesNativePrefix { return childViews[index] }
        return layoutAttachment!.store.child(of: self, at: index)
    }

    func compileLayoutRules() -> LayoutRules {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.styleReads += 1
        #endif
        return LayoutRules(storedLayoutStyle)
    }

    var layoutRules: LayoutRules {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.ruleReads += 1
        #endif
        let attachment = layoutAttachment!
        var rules = attachment.store.rules(attachment.token)
        if collapsesLayout { rules.visibility = .excluded }
        return rules
    }

    func measureLeaf(proposal: LayoutProposal) -> LayoutMetrics {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.measure(self, proposal)
        #endif
        let constraints = LayoutConstraints(proposal)
        let size = constraints.constrain(measure(constraints))
        let baseline = (self as? any LayoutBaselineProviding)?.layoutBaselines(for: size)
        return LayoutMetrics(
            size: LayoutSize(width: size.width, height: size.height),
            firstBaseline: baseline?.firstFromTop,
            lastBaseline: baseline.map { size.height - $0.lastFromBottom })
    }

    func withLayoutState<Result>(_ body: (inout LayoutState) -> Result) -> Result {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.stateAccesses += 1
        #endif
        let attachment = ensureLayoutAttachment()
        return attachment.store.withState(attachment.token, body)
    }
}

extension View {
    /// Creates a flex container. Only arranged members participate in automatic layout.
    public convenience init(
        flow: LayoutFlow, gap: Double = 0, alignment: LayoutAlignment = .stretch,
        wrap: LayoutWrap = .noWrap, sizing: LayoutFlexSizing = .flexible
    ) {
        self.init()
        storedLayoutStyle.flow = flow
        storedLayoutStyle.gap = gap
        storedLayoutStyle.alignItems = alignment
        storedLayoutStyle.wrap = wrap
        storedLayoutStyle.flexSizing = sizing
    }

    /// Creates a grid container that stretches automatic items into their grid areas.
    public convenience init(grid: LayoutGrid) {
        self.init()
        storedLayoutStyle.grid = grid
        storedLayoutStyle.alignItems = .stretch
    }

    /// Box and child layout in logical points. Views shrink by default.
    public var layoutStyle: LayoutStyle {
        get { storedLayoutStyle }
        set {
            if uiContext.deferringLayoutChanges {
                uiContext.layoutEdits.append { self.layoutStyle = newValue }
                return
            }
            let old = storedLayoutStyle
            guard old != newValue else { return }
            storedLayoutStyle = newValue
            if let attachment = layoutAttachment {
                #if LAYOUT_PHASES
                let started = ContinuousClock.now
                #endif
                attachment.store.updateRules(attachment.token, compileLayoutRules())
                #if LAYOUT_PHASES
                LayoutDiagnostics.current.ruleUpdateTime += started.duration(to: .now)
                #endif
            }
            if old.visibility != newValue.visibility { recordMutation(.visibility) }
            if old.overflow != newValue.overflow { clipsToBounds = newValue.overflow != .visible }
            if old.flow != newValue.flow {
                for case let separator as Separator in childViews
                where separator.orientation == .automatic {
                    separator.invalidateIntrinsicContentSize()
                    separator.setNeedsDisplay()
                }
            }
            invalidateLayout(.style)
        }
    }

    /// Inline direction for this view when it is a layout root.
    public var layoutDirection: LayoutDirection {
        get { storedLayoutDirection }
        set {
            if uiContext.deferringLayoutChanges {
                uiContext.layoutEdits.append { self.layoutDirection = newValue }
                return
            }
            guard storedLayoutDirection != newValue else { return }
            storedLayoutDirection = newValue
            invalidateLayout(.environment)
        }
    }

    /// Most recent logical geometry, including baselines, insets and overflow.
    public var layoutResult: LayoutResult? {
        guard let attachment = layoutAttachment else { return nil }
        return attachment.store.withState(attachment.token) { $0.result }
    }

    /// Swift-managed layout members in native child order.
    public var arrangedSubviews: [View] { children(in: .arranged) }

    /// Adopts a Swift-managed layout member once.
    public func addArrangedSubview(_ view: View) { appendChild(view, in: .arranged) }

    /// Removes a view only if this attachment owns it.
    public func removeArrangedSubview(_ view: View) { removeChild(view, from: .arranged) }

    /// Replaces the Swift-managed layout members while retaining private siblings.
    public func replaceArrangedSubviews(with views: [View]) {
        replaceChildren(views, in: .arranged)
    }

    /// Foreign renderers can edit only the members of their own slot.
    package func replaceForeignSubviews(with views: [View]) { replaceChildren(views, in: .foreign) }

    var layoutRoot: View {
        if let root = layoutAttachment?.store.root { return root }
        var root = self
        while root.childSlot.participates, let parent = root.parentView { root = parent }
        root.restoreOrphanedLayout()
        return root
    }

    func invalidateLayout(_ change: LayoutChange) {
        LayoutSolver.invalidate(self, change)
        #if LAYOUT_PHASES
        let started = ContinuousClock.now
        #endif
        layoutRoot.setNeedsLayout()
        #if LAYOUT_PHASES
        LayoutDiagnostics.current.scheduleTime += started.duration(to: .now)
        #endif
    }

    func layoutMembershipChanged(
        from start: Int = 0, keepingLast tail: Int = 0, appending child: View? = nil
    ) {
        layoutAttachment?.store.updateChildren(
            of: self, appending: child, edit: (start, tail))
        invalidateLayout(.children)
    }

    func measureLayout(_ constraints: LayoutConstraints) -> Size {
        guard !measuringLayout else { return constraints.constrain(.zero) }
        measuringLayout = true
        let nested = uiContext.deferringLayoutChanges
        var proposal = constraints.proposal
        let root = layoutRoot
        // A nested size query can be the last owner of the connected root.
        defer { withExtendedLifetime(root) {} }
        proposal.direction = root.layoutDirection
        uiContext.deferringLayoutChanges = true
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        #endif
        let metrics = LayoutSolver.measure(self, proposal: proposal)
        #if LAYOUT_PHASES
        ViewLayoutDiagnostics.current.solver += start.duration(to: .now)
        #endif
        measuringLayout = false
        if !nested { uiContext.finishLayoutPass() }
        return Size(width: metrics.size.width, height: metrics.size.height)
    }

    func solveLayout() {
        var proposal = LayoutConstraints.tight(frame.size).proposal
        proposal.direction = layoutDirection
        uiContext.deferringLayoutChanges = true
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        #endif
        let changed = LayoutSolver.layout(self, proposal: proposal)
        #if LAYOUT_SOLVE
        LayoutSolveTiming.placed()
        #endif
        #if LAYOUT_PHASES
        let solved = ContinuousClock.now
        #elseif LAYOUT_DIAGNOSTICS
        changed.record(in: ViewLayoutDiagnostics.current)
        #endif
        uiContext.deliveryWindow = window
        changed.forEach { node, parent, frame in
            guard node !== self, parent?.isArrangedSubviewExiting(node) != true else { return }
            uiContext.arrangingViewID = node.id
            uiContext.deliveryRecipient = node.id
            if uiContext.deliveryParent !== parent { uiContext.deliveryParent = parent }
            #if LAYOUT_DIAGNOSTICS
            ViewLayoutDiagnostics.current.arrange(node)
            #endif
            node.arrange(
                in: Rect(x: frame.x, y: frame.y, width: frame.size.width, height: frame.size.height)
            )
        }
        uiContext.arrangingViewID = nil
        uiContext.deliveryRecipient = nil
        uiContext.deliveryParent = nil
        uiContext.deliveryWindow = nil
        uiContext.flushGeometry()
        #if LAYOUT_SOLVE
        LayoutSolveTiming.applied()
        #endif
        #if LAYOUT_PHASES
        ViewLayoutDiagnostics.current.delivery += solved.duration(to: .now)
        ViewLayoutDiagnostics.current.solver += start.duration(to: solved)
        #endif
        changed.recycle(in: layoutAttachment!.store)
        uiContext.finishLayoutPass()
    }
}

extension UIContext {
    #if LAYOUT_SUBSTITUTION
    // The validation driver uses ordinary child slots to avoid attaching
    // Aufbau. Keep frame setters, batching and deferred edits active while
    // the reference engine supplies its ordered change list.
    package func deliverReferenceFrames(_ changes: [(View, Rect)], root: View) {
        deferringLayoutChanges = true
        deliveryWindow = root.window
        for (view, rect) in changes {
            arrangingViewID = view.id
            deliveryRecipient = view.id
            deliveryParent = view.parentView
            view.arrange(in: rect)
        }
        arrangingViewID = nil
        deliveryRecipient = nil
        deliveryParent = nil
        deliveryWindow = nil
        flushGeometry()
        finishLayoutPass()
    }
    #endif

    func finishLayoutPass() {
        deferringLayoutChanges = false
        guard !layoutEdits.isEmpty else { return }
        let edits = layoutEdits
        layoutEdits = []
        for edit in edits { edit() }
    }
}
