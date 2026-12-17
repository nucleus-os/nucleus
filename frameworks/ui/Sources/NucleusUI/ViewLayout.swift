@_exported import AufbauCore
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

@MainActor
private struct ViewLayoutHost: @MainActor LayoutHost {
    func parent(of node: View) -> View? {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.parentReads += 1
        #endif
        return node.childSlot.participates ? node.parentView : nil
    }

    func childCount(of node: View) -> Int {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.countReads += 1
        #endif
        return node.layoutMemberCount
    }

    func child(at index: Int, of node: View) -> View {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.childReads += 1
        #endif
        if node.layoutMemberCount == node.childViews.count { return node.childViews[index] }
        // Mixed containers index the native slots once per membership edit.
        if node.mixedLayoutIndices == nil {
            node.mixedLayoutIndices = node.childViews.indices.filter {
                node.childViews[$0].childSlot.participates
            }
        }
        return node.childViews[node.mixedLayoutIndices![index]]
    }

    func style(of node: View) -> LayoutStyle {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.styleReads += 1
        #endif
        var style = node.storedLayoutStyle
        if node.collapsesLayout { style.visibility = .excluded }
        return style
    }

    func measure(_ node: View, proposal: LayoutProposal) -> LayoutMetrics {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.measurements += 1
        ViewLayoutDiagnostics.current.measured.insert(ObjectIdentifier(node))
        #endif
        let constraints = LayoutConstraints(proposal)
        let size = constraints.constrain(node.measure(constraints))
        let baseline = (node as? any LayoutBaselineProviding)?.layoutBaselines(for: size)
        return LayoutMetrics(
            size: LayoutSize(width: size.width, height: size.height),
            firstBaseline: baseline?.firstFromTop,
            lastBaseline: baseline.map { size.height - $0.lastFromBottom })
    }

    func withLayoutState<Result>(
        of node: View, _ body: (inout LayoutState) -> Result
    ) -> Result {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.stateAccesses += 1
        #endif
        return body(&node.layoutState)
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
            invalidateLayout(.style)
        }
    }

    /// Most recent logical geometry, including baselines, insets and overflow.
    public var layoutResult: LayoutResult? { layoutState.result }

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
        var root = self
        while root.childSlot.participates, let parent = root.parentView { root = parent }
        return root
    }

    func invalidateLayout(_ change: LayoutChange) {
        var host = ViewLayoutHost()
        LayoutSolver.invalidate(self, change, in: &host)
        layoutRoot.setNeedsLayout()
    }

    func layoutMembershipChanged() {
        mixedLayoutIndices = nil
        invalidateLayout(.children)
    }

    func measureLayout(_ constraints: LayoutConstraints) -> Size {
        guard !measuringLayout else { return constraints.constrain(.zero) }
        measuringLayout = true
        let nested = uiContext.deferringLayoutChanges
        var host = ViewLayoutHost()
        var proposal = constraints.proposal
        proposal.direction = layoutRoot.layoutDirection
        uiContext.deferringLayoutChanges = true
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        #endif
        let metrics = LayoutSolver.measure(self, proposal: proposal, in: &host)
        #if LAYOUT_PHASES
        ViewLayoutDiagnostics.current.solver += start.duration(to: .now)
        #endif
        measuringLayout = false
        if !nested { uiContext.finishLayoutPass() }
        return Size(width: metrics.size.width, height: metrics.size.height)
    }

    func solveLayout() {
        var host = ViewLayoutHost()
        var proposal = LayoutConstraints.tight(frame.size).proposal
        proposal.direction = layoutDirection
        uiContext.deferringLayoutChanges = true
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        #endif
        let changed = LayoutSolver.layout(self, proposal: proposal, in: &host)
        #if LAYOUT_PHASES
        let solved = ContinuousClock.now
        #elseif LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.changed += changed.count
        #endif
        for node in changed where node !== self {
            guard let frame = node.layoutState.result?.frame,
                node.parentView?.isArrangedSubviewExiting(node) != true
            else { continue }
            uiContext.arrangingView = node
            #if LAYOUT_DIAGNOSTICS
            ViewLayoutDiagnostics.current.arrange(node)
            #endif
            node.arrange(
                in: Rect(x: frame.x, y: frame.y, width: frame.size.width, height: frame.size.height)
            )
        }
        uiContext.arrangingView = nil
        #if LAYOUT_PHASES
        ViewLayoutDiagnostics.current.delivery += solved.duration(to: .now)
        ViewLayoutDiagnostics.current.solver += start.duration(to: solved)
        #endif
        uiContext.finishLayoutPass()
    }
}

extension UIContext {
    func finishLayoutPass() {
        deferringLayoutChanges = false
        guard !layoutEdits.isEmpty else { return }
        let edits = layoutEdits
        layoutEdits = []
        for edit in edits { edit() }
    }
}
