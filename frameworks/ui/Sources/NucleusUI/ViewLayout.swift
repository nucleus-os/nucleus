import NucleusGeometry
#if canImport(Tracy)
internal import Tracy
#endif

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
        // LayoutAxis already canonicalized the range. Intrinsic minimum
        // content collapses to the lower bound even when it is positive.
        minWidth = offer.width.definite ?? offer.width.minimum
        minHeight = offer.height.definite ?? offer.height.minimum
        maxWidth = max(minWidth, maximum(offer.width))
        maxHeight = max(minHeight, maximum(offer.height))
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
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.mixedChildReads += 1
        #endif
        return layoutAttachment!.store.child(of: self, at: index)
    }

    private func storeLayoutStyle(_ style: borrowing LayoutStyle) {
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        defer { ViewLayoutDiagnostics.current.compiling += start.duration(to: .now) }
        #endif
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.styleReads += 1
        #endif
        authoredLayout = LayoutRules.Authored(style)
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
        // Even a tight offer must run the callback before reading baselines.
        let measured = measure(constraints)
        #if LAYOUT_DIAGNOSTICS
        if constraints.hasTightWidth && constraints.hasTightHeight {
            ViewLayoutDiagnostics.current.tightMeasurements += 1
        }
        #endif
        let size =
            constraints.hasTightWidth && constraints.hasTightHeight
            ? Size(width: constraints.minWidth, height: constraints.minHeight)
            : constraints.constrain(measured)
        let baseline = layoutBaselineProvider?.layoutBaselines(for: size)
        return LayoutMetrics(
            size: LayoutSize(width: size.width, height: size.height),
            firstBaseline: baseline?.firstFromTop,
            lastBaseline: baseline.map { size.height - $0.lastFromBottom })
    }

    func withLayoutState<Result>(_ body: (inout LayoutState) -> Result) -> Result {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.stateAccesses += 1
        #endif
        // The root establishes the connected store before traversal.
        // Keep first attachment and survivor restoration out of the loop.
        let attachment: LayoutAttachment
        if let current = layoutAttachment, !current.store.retiring {
            attachment = current
        } else {
            attachment = ensureLayoutAttachment()
        }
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
        var style = LayoutStyle.viewDefault
        style.flow = flow
        style.gap = gap
        style.alignItems = alignment
        style.wrap = wrap
        style.flexSizing = sizing
        storeLayoutStyle(style)
    }

    /// Creates a grid container that stretches automatic items into their grid areas.
    public convenience init(grid: LayoutGrid) {
        self.init()
        var style = LayoutStyle.viewDefault
        style.grid = grid
        style.alignItems = .stretch
        storeLayoutStyle(style)
    }

    /// Box and child layout in logical points. Views shrink by default.
    public var layoutStyle: LayoutStyle {
        get { authoredLayout.style }
        set {
            if uiContext.deferringLayoutChanges {
                uiContext.layoutEdits.append { self.layoutStyle = newValue }
                return
            }
            // A changed dimension proves inequality without expanding
            // the previous authored style. Preserve exact authored equality
            // for gaps and other fields that can compile to the same rules.
            let old = authoredLayout.rules
            if old.width == newValue.width, old.height == newValue.height,
                authoredLayout.style == newValue
            {
                return
            }
            storeLayoutStyle(newValue)
            if let attachment = layoutAttachment {
                #if LAYOUT_PHASES
                let started = ContinuousClock.now
                #endif
                attachment.store.updateRules(attachment.token, authoredLayout.rules)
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
        guard let attachment = layoutAttachment else { return detachedLayout?.result }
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
        #if canImport(Tracy)
        let tracing = Trace.enabled
        let evaluation = tracing ? Trace.beginZone("nucleus.layout.evaluate") : nil
        #endif
        let changed = LayoutSolver.layout(self, proposal: proposal)
        #if canImport(Tracy)
        evaluation?.end()
        #endif
        #if LAYOUT_SOLVE
        LayoutSolveTiming.placed()
        #endif
        #if LAYOUT_PHASES
        let solved = ContinuousClock.now
        #elseif LAYOUT_DIAGNOSTICS
        changed.record(in: ViewLayoutDiagnostics.current)
        #endif
        #if canImport(Tracy)
        let delivery = tracing ? Trace.beginZone("nucleus.layout.deliver") : nil
        #endif
        changed.deliver(to: self)
        #if canImport(Tracy)
        delivery?.end()
        #endif
        #if LAYOUT_SOLVE
        LayoutSolveTiming.applied()
        #endif
        #if LAYOUT_PHASES
        ViewLayoutDiagnostics.current.delivery += solved.duration(to: .now)
        ViewLayoutDiagnostics.current.solver += start.duration(to: solved)
        #endif
        #if LAYOUT_PHASES
        let finishing = ContinuousClock.now
        #endif
        changed.recycle(in: layoutAttachment!.store)
        uiContext.finishLayoutPass()
        #if LAYOUT_PHASES
        ViewLayoutDiagnostics.current.finishingPass += finishing.duration(to: .now)
        #endif
    }
}

extension UIContext {
    #if LAYOUT_SUBSTITUTION
    // The validation driver uses ordinary child slots to avoid attaching
    // Aufbau. Keep frame setters, batching and deferred edits active while
    // the reference engine supplies its ordered change list.
    package func deliverReferenceFrames(_ changes: [(View, Rect)], root: View) {
        deferringLayoutChanges = true
        withFrameDelivery(in: root.window) {
            for (view, rect) in changes {
                selectDeliveryParent(view.parentView)
                arrange(view, at: -1, in: rect)
            }
        }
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
