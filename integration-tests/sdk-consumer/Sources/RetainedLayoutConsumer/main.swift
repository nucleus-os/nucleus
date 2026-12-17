import Aufbau
import Nucleus

@MainActor
func compareLayouts() throws {
    let scene = WindowScene(inMemoryWindows: [])
    try scene.uiContext.construct {
        let tree = LayoutTree()
        let root = View(flow: .row, gap: 4)
        let style = LayoutStyle(width: .percent(0.5), height: .points(16))
        let cell = View()
        cell.layoutStyle = style
        root.addArrangedSubview(cell)
        let parent = tree.create(style: root.layoutStyle)
        let child = tree.create(style: cell.layoutStyle)
        try tree.insert(child, into: parent)
        for width in [101.5, 203.25, 101.5] {
            root.arrange(in: Rect(x: 8, y: 4, width: width, height: 40))
            try tree.layout(
                parent,
                proposal: LayoutProposal(
                    width: LayoutAxis(definite: width), height: LayoutAxis(definite: 40)))
            let expected = try tree.result(of: child)
            precondition(cell.layoutResult == expected && cell.frame.size.width == width / 2)
        }
        cell.layoutStyle.width = .percent(0.25)
        try tree.setStyle(cell.layoutStyle, for: child)
        root.layoutIfNeeded()
        let proposal = LayoutProposal(
            width: LayoutAxis(definite: 101.5), height: LayoutAxis(definite: 40))
        let changes = try tree.layout(parent, proposal: proposal)
        let updated = try tree.result(of: child)
        precondition(changes.count == 1 && changes.first === child)
        precondition(cell.layoutResult == updated && cell.frame.size.width == 101.5 / 4)
        let clean = try tree.layout(parent, proposal: proposal)
        precondition(clean.isEmpty && !root.needsLayout)
    }
}

try compareLayouts()
