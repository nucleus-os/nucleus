package import BitmeadowUI

/// The same list for the display fixtures and the independent pixel oracle.
/// Extra views subdivide one static square at fixed depth. Extra rows move
/// only when the first label wraps.
@MainActor
package final class MutationList: View {
    package static let extent = 384.0
    // Leave the whole sampling halo between the glass and this square.
    package static let gridX = 270.0

    package enum Change: String, CaseIterable, Sendable {
        case text, wrap, move, idle
    }

    package struct State: Equatable, Sendable {
        var wide = false
        var alternate = false
        var shifted = false

        package init() {}

        var title: String {
            let prefix = alternate ? "Draft B" : "Notes A"
            return prefix + (wide ? " for the next meeting" : "")
        }

        package mutating func apply(_ change: Change) {
            switch change {
            case .text: alternate.toggle()
            case .wrap: wide.toggle()
            case .move: shifted.toggle()
            case .idle: break
            }
        }
    }

    package struct Work: Equatable {
        package init() {}

        package var measured = 0
        package var arranged = 0
        package var changed = 0
    }

    private final class Row: View {
        let label = Label()
        weak var list: MutationList?

        override func measure(_ constraints: LayoutConstraints) -> Size {
            list?.work.measured += 1
            return label.measure(constraints)
        }

        override func arrange(in rect: Rect) {
            list?.work.arranged += 1
            if frame != rect { list?.work.changed += 1 }
            super.arrange(in: rect)
        }

        override func layout() { label.frame = bounds }
    }

    private let rows: [Row]
    private let viewport: ScrollView?
    private var titleRow: Int { viewport == nil ? 0 : 7 }
    private let accent = View()
    package private(set) var work = Work()
    package private(set) var state: State

    package var geometry: [Rect] { rows.flatMap { [$0.frame, $0.label.frame] } }

    package init(
        side: Int, count: Int, state: State = State(), glass: Bool = true, scrolling: Bool = false
    ) {
        self.state = state
        viewport = scrolling ? ScrollView() : nil
        rows = (0..<count).map { _ in Row() }
        super.init()
        precondition(rows.indices.contains(titleRow))
        frame = Rect(width: Self.extent, height: Self.extent)
        backgroundColor = Color(0.09, 0.10, 0.12, 1)
        let column = View(flow: .column, gap: 3)
        let area = Rect(x: 10, y: 14, width: 116, height: 226)
        if let viewport {
            viewport.frame = area
            viewport.indicators = []
            column.frame = Rect(width: area.width, height: 480)
            viewport.documentView = column
            addSubview(viewport)
        } else {
            column.frame = area
            addSubview(column)
        }
        for (i, row) in rows.enumerated() {
            row.list = self
            row.label.text = i == titleRow ? state.title : "Item \(i)"
            row.label.textColor = Color(0.60, 0.63, 0.67, 1)
            row.label.fontSize = 11
            row.label.lineBreakMode = .byWordWrapping
            row.label.numberOfLines = 3
            row.addSubview(row.label)
            row.layoutStyle.shrink = 0
            column.addArrangedSubview(row)
        }
        if glass {
            let panel = VisualEffectView(
                material: .popover, blendingMode: .withinWindow, state: .active)
            panel.frame = Rect(x: 35, y: 8, width: 92, height: 208)
            addSubview(panel)
        }

        let grid = View()
        grid.frame = Rect(x: Self.gridX, y: 14, width: 100, height: 100)
        addSubview(grid)
        let edge = 100.0 / Double(side)
        for i in 0..<(side * side) {
            let tile = View()
            tile.frame = Rect(
                x: Double(i % side) * edge, y: Double(i / side) * edge,
                width: edge, height: edge)
            tile.backgroundColor = Color(0.13, 0.14, 0.16, 1)
            grid.addSubview(tile)
        }
        accent.backgroundColor = Color(0.29, 0.32, 0.36, 1)
        accent.frame = Rect(x: 148, y: 132, width: 68, height: 8)
        accent.transform = .translation(x: state.shifted ? 4 : 0, y: 0)
        addSubview(accent)
    }

    /// Scroll a point per frame, keeping the edited title beneath the glass.
    package func scroll(step: Int) -> Bool {
        guard let viewport else { return false }
        let phase = step % 180
        let y = Double(min(phase, 180 - phase))
        viewport.contentOffset = Point(x: 0, y: y)
        let title = rows[titleRow].frame
        return viewport.contentOffset.y == y && title.y >= y && title.y + title.height <= y + 200
    }

    package func apply(_ change: Change) {
        work = Work()
        state.apply(change)
        switch change {
        case .text, .wrap:
            rows[titleRow].label.text = state.title
            rows[titleRow].invalidateIntrinsicContentSize()
        case .move:
            accent.transform = .translation(x: state.shifted ? 4 : 0, y: 0)
        case .idle: break
        }
    }
}
