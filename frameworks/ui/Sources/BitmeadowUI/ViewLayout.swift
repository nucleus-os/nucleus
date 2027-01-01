import BitmeadowGeometry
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

    init(_ offer: Offer) {
        func maximum(_ axis: OfferAxis) -> Double {
            if axis.fixed >= 0 { return axis.fixed }
            if axis.space >= 0 { return axis.space }
            return axis.space == OfferAxis.minContent ? axis.minimum : .infinity
        }
        // The offer already canonicalized the range. Intrinsic minimum
        // content collapses to the lower bound even when it is positive.
        minWidth = offer.width.definite.or(offer.width.minimum)
        minHeight = offer.height.definite.or(offer.height.minimum)
        maxWidth = max(minWidth, maximum(offer.width))
        maxHeight = max(minHeight, maximum(offer.height))
    }
}

extension View {
    private func storeLayoutStyle(_ style: borrowing LayoutStyle) {
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        defer { ViewLayoutDiagnostics.current.compiling += start.duration(to: .now) }
        #endif
        authoredLayout = AuthoredStyle(style)
    }

    func measureLeaf(_ constraints: LayoutConstraints) -> Metrics {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.measure(self, constraints)
        #endif
        // Even a tight offer must run the callback before reading baselines.
        let measured = measure(constraints)
        let size =
            constraints.hasTightWidth && constraints.hasTightHeight
            ? Size(width: constraints.minWidth, height: constraints.minHeight)
            : constraints.constrain(measured)
        let extent = Extent(width: size.width, height: size.height)
        guard let provider = layoutBaselineProvider else { return Metrics(extent) }
        let baseline = provider.layoutBaselines(for: size)
        return Metrics(
            extent, first: baseline.firstFromTop, last: size.height - baseline.lastFromBottom)
    }
}

/// Why a view's layout must be read again.
enum LayoutChange {
    case style, content, children
}

extension View {
    /// Creates a stack of arranged subviews. By default the stack fills
    /// its axis in priority order and stretches automatic cross sizes.
    /// Use `init(flow:gap:alignment:wrap:sizing:)` for explicit flex weights.
    public convenience init(
        axis: StackAxis, spacing: Double = 0, alignment: LayoutAlignment = .stretch,
        distribution: StackDistribution = .fill
    ) {
        let sizing: LayoutFlexSizing =
            switch distribution {
            case .fill, .equalSpacing: .fill
            case .fillEqually: .equal
            case .fillProportionally: .proportional
            }
        self.init(
            flow: axis == .horizontal ? .row : .column,
            gap: spacing, alignment: alignment, sizing: sizing)
        if distribution == .equalSpacing { layoutStyle.justifyContent = .spaceBetween }
    }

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
            if authoredLayout.width == newValue.width, authoredLayout.height == newValue.height,
                authoredLayout.style == newValue
            {
                return
            }
            let visibility = authoredLayout.visibility
            let overflow = authoredLayout.overflow
            let flow = authoredLayout.flow
            storeLayoutStyle(newValue)
            if visibility != newValue.visibility { recordMutation(.visibility) }
            if overflow != newValue.overflow { clipsToBounds = newValue.overflow != .visible }
            if flow != newValue.flow, !childViews.isEmpty {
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
            invalidateLayout(.content)
        }
    }

    /// Most recent logical geometry, including baselines, insets and overflow.
    public var layoutResult: LayoutResult? {
        guard let attachment = layoutAttachment else { return detachedLayout?.result }
        return attachment.store.published(attachment.slot)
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

    func invalidateLayout(_ change: LayoutChange, schedule: Bool = true) {
        #if LAYOUT_PHASES
        let started = ContinuousClock.now
        #endif
        if let attachment = layoutAttachment {
            switch change {
            case .style: attachment.store.restyle(self)
            case .content: attachment.store.invalidate(attachment.slot)
            case .children:
                attachment.store.membersChanged(self)
                attachment.store.invalidate(attachment.slot)
            }
        }
        #if LAYOUT_PHASES
        let invalidated = ContinuousClock.now
        LayoutDiagnostics.current.invalidationTime += started.duration(to: invalidated)
        #endif
        if schedule { layoutRoot.setNeedsLayout() }
        #if LAYOUT_PHASES
        LayoutDiagnostics.current.scheduleTime += invalidated.duration(to: .now)
        #endif
    }

    func layoutMembershipChanged() { invalidateLayout(.children) }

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
        let evaluation = tracing ? Trace.beginZone("bitmeadow.layout.evaluate") : nil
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
        let delivery = tracing ? Trace.beginZone("bitmeadow.layout.deliver") : nil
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
        changed.recycle()
        uiContext.finishLayoutPass()
        #if LAYOUT_PHASES
        ViewLayoutDiagnostics.current.finishingPass += finishing.duration(to: .now)
        #endif
    }
}

extension UIContext {
    #if LAYOUT_SUBSTITUTION
    // The validation driver uses ordinary child slots to bypass the native
    // solver. Keep frame setters, batching and deferred edits active while
    // the reference engine supplies its ordered change list.
    package func deliverReferenceFrames(_ changes: [(View, Rect)], root: View) {
        deferringLayoutChanges = true
        withFrameDelivery(in: root.window) {
            for (view, rect) in changes {
                selectDeliveryParent(view.parentView!)
                arrange(view, in: rect)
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
