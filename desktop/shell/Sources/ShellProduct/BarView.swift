package import BitmeadowUI

/// The bar: three sections of widgets, with chrome drawn behind them.
///
/// Sections are named along the main axis — start, center, end — rather than
/// left and right, because the same bar runs vertically down a screen edge and
/// "left" would then be a lie.
@MainActor
package final class BarView: View {
    package enum Section: Sendable, Equatable, CaseIterable {
        case start, center, end
    }

    /// Which way the bar runs. A vertical bar stacks its widgets and the
    /// sections run top, middle, bottom.
    package var axis: LayoutFlow = .row {
        didSet {
            guard axis != oldValue else { return }
            for stack in sectionStacks.values { stack.layoutStyle.flow = axis }
            updateAnchors()
        }
    }

    package var thickness: Double = 30 {
        didSet {
            guard thickness != oldValue else { return }
            updateAnchors()
        }
    }

    /// Space between widgets within a section.
    package var widgetSpacing: Double = 6 {
        didSet {
            guard widgetSpacing != oldValue else { return }
            for stack in sectionStacks.values { stack.layoutStyle.gap = widgetSpacing }
            setNeedsLayout()
        }
    }

    /// Room between the bar's edge and the start and end sections.
    package var edgeMargin: Double = 10 {
        didSet { if edgeMargin != oldValue { updateAnchors() } }
    }

    /// Padding inside a capsule, around the widgets it covers.
    package var capsulePadding: Double = 6 {
        didSet { if capsulePadding != oldValue { updateChrome() } }
    }

    package var capsuleColor: ColorSpec = .role(.surfaceVariant) {
        didSet { if capsuleColor != oldValue { updateChrome() } }
    }

    package var hoverColor: ColorSpec = .role(.hover) {
        didSet { if hoverColor != oldValue { updateChrome() } }
    }

    /// Chrome sits *behind* the widgets and outside their layout.
    ///
    /// A hover highlight drawn by the widget would either take part in the
    /// layout — moving its neighbours when the pointer arrives — or be clipped
    /// at the section's edge. Neither is acceptable for a highlight that is
    /// meant to be a wash of colour under something, so the bar draws it in a
    /// layer of its own that no widget can affect.
    private let underlay = BarUnderlayView()
    private var sectionStacks: [Section: View] = [:]
    private var widgets: [Section: [BarWidget]] = [:]

    package override init() {
        super.init()
        // A layer-shell panel owns its complete visual surface. Relying on the
        // render accumulator's fallback clear leaves the Wayland buffer
        // transparent wherever no widget paints and exposes the background
        // surface beneath it.
        backgroundColor = Color(0, 0, 0, 1)
        addSubview(underlay)
        for section in Section.allCases {
            let stack = View(flow: .row, gap: widgetSpacing, alignment: .center)
            sectionStacks[section] = stack
            widgets[section] = []
            addArrangedSubview(stack)
        }
        updateAnchors()
    }

    // MARK: - Widgets

    package func widgets(in section: Section) -> [BarWidget] {
        widgets[section] ?? []
    }

    /// Replace a section's widgets.
    ///
    /// Whole-section replacement rather than insert and remove, because that is
    /// what a configuration reload produces: the widget list is authored as a
    /// list, and reconciling it item by item would be inventing an edit script
    /// nobody wrote.
    package func setWidgets(_ replacement: [BarWidget], in section: Section) {
        guard let stack = sectionStacks[section] else { return }
        for widget in widgets[section] ?? [] {
            widget.barNeedsChromeUpdate = nil
        }
        widgets[section] = replacement
        for widget in replacement {
            widget.barNeedsChromeUpdate = { [weak self] in self?.updateChrome() }
        }
        stack.replaceArrangedSubviews(with: replacement)
        setNeedsLayout()
        updateChrome()
    }

    /// Every widget, in section order.
    package var allWidgets: [BarWidget] {
        Section.allCases.flatMap { widgets[$0] ?? [] }
    }

    /// Ask every widget to re-read what it displays.
    package func refreshWidgets() {
        for widget in allWidgets { widget.refresh() }
    }

    // MARK: - Layout

    package override var intrinsicContentSize: Size {
        axis == .row
            ? Size(width: 0, height: thickness)
            : Size(width: thickness, height: 0)
    }

    package override func layout() {
        super.layout()
        underlay.frame = bounds
        updateChrome()
    }

    private func updateAnchors() {
        layoutContainer = SectionAnchors(
            horizontal: axis == .row, margin: edgeMargin, natural: intrinsicContentSize)
    }

    /// Each section owns a fixed anchor on the whole bar. Resizing the
    /// taskbar leaves the clock centered, even with an empty tray.
    private struct SectionAnchors: LayoutContainer {
        let horizontal: Bool
        let margin: Double
        let natural: Size

        func layout(in constraints: LayoutConstraints, children: borrowing LayoutChildren) -> Size {
            let size = constraints.constrain(natural)
            let available = horizontal ? size.width : size.height
            for (i, section) in Section.allCases.enumerated() {
                let fitting = children.measure(i, in: constraints.looseningMinima).size
                let length = horizontal ? fitting.width : fitting.height
                let space = available - length
                let offset =
                    switch section {
                    case .start: margin
                    case .center: space / 2
                    case .end: space - margin
                    }
                let x = horizontal && children.direction == .rightToLeft ? space - offset : offset
                let origin = horizontal ? Point(x: x, y: 0) : Point(x: 0, y: offset)
                let box =
                    horizontal
                    ? Size(width: length, height: size.height)
                    : Size(width: size.width, height: length)
                children.place(i, at: origin, in: .tight(box))
            }
            return size
        }
    }

    // MARK: - Chrome

    /// Recompute the capsules and hover highlights drawn behind the widgets.
    func updateChrome() {
        var runs: [BarUnderlayView.Shape] = []
        let radius =
            axis == .row
            ? bounds.size.height / 2
            : bounds.size.width / 2

        for section in Section.allCases {
            for run in capsuleRuns(in: section) {
                guard let box = unionFrame(of: run) else { continue }
                runs.append(
                    BarUnderlayView.Shape(
                        rect: box.insetBy(-capsulePadding),
                        cornerRadius: radius,
                        color: resolve(capsuleColor)))
            }
        }

        // Hover sits above the capsules and below the widgets, so a hovered
        // widget inside a capsule reads as lit rather than outlined.
        var hovers: [BarUnderlayView.Shape] = []
        for widget in allWidgets where widget.isHovered {
            guard let box = unionFrame(of: [widget]) else { continue }
            hovers.append(
                BarUnderlayView.Shape(
                    rect: box.insetBy(-capsulePadding / 2),
                    cornerRadius: radius,
                    color: resolve(hoverColor)))
        }

        underlay.shapes = runs + hovers
    }

    /// Consecutive capsule-showing widgets, grouped.
    ///
    /// Adjacency is the whole rule: a run is broken by a widget that declines a
    /// capsule, so `[a b] c [d]` is two capsules and a bare widget rather than
    /// one capsule with a hole in it.
    func capsuleRuns(in section: Section) -> [[BarWidget]] {
        var runs: [[BarWidget]] = []
        var current: [BarWidget] = []
        for widget in widgets[section] ?? [] {
            if widget.showsCapsule && !widget.isHidden {
                current.append(widget)
            } else if !current.isEmpty {
                runs.append(current)
                current = []
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// The rectangle covering a run, in bar coordinates.
    private func unionFrame(of run: [BarWidget]) -> Rect? {
        guard !run.isEmpty else { return nil }
        var result: Rect?
        for widget in run {
            let frame = convert(widget.bounds, from: widget)
            result = result.map { $0.union(frame) } ?? frame
        }
        return result
    }
}

/// Draws the bar's chrome: capsules behind runs of widgets, and hover
/// highlights. Owns no widgets and takes no input — it is a backdrop.
@MainActor
final class BarUnderlayView: View {
    struct Shape: Equatable {
        var rect: Rect
        var cornerRadius: Double
        var color: Color
    }

    var shapes: [Shape] = [] {
        didSet { if shapes != oldValue { setNeedsDisplay() } }
    }

    override init() {
        super.init()
        isAccessibilityElement = false
    }

    /// The backdrop is never a target: a click belongs to the widget above it,
    /// and a hit here would swallow one.
    override func hitTest(_ point: Point) -> View? { nil }

    override func draw(in context: GraphicsContext) {
        for shape in shapes {
            context.fillColor = shape.color
            var path = Path()
            path.addRoundedRect(shape.rect, radius: shape.cornerRadius)
            context.fill(path)
        }
    }
}
