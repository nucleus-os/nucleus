import Nucleus

@MainActor
func checkLayout() {
    let scene = WindowScene(inMemoryWindows: [])
    scene.uiContext.construct {
        let root = View(flow: .row, gap: 4)
        let cell = View()
        cell.layoutStyle = LayoutStyle(width: .percent(0.5), height: .points(16))
        let sibling = View()
        sibling.layoutStyle = LayoutStyle(width: .points(8), height: .points(16))
        root.replaceArrangedSubviews(with: [cell, sibling])
        @MainActor func check(_ width: Double) {
            precondition(
                cell.layoutResult?.frame.size.width == width && cell.frame.size.width == width)
            precondition(
                sibling.layoutResult?.frame.x == width + 4 && sibling.frame.origin.x == width + 4)
            precondition(!root.needsLayout)
        }
        for width in [101.5, 203.25, 101.5] {
            root.arrange(in: Rect(x: 8, y: 4, width: width, height: 40))
            check(width / 2)
        }
        cell.layoutStyle.width = .percent(0.25)
        root.layoutIfNeeded()
        check(101.5 / 4)
        root.layoutIfNeeded()
        check(101.5 / 4)
    }
}

checkLayout()
