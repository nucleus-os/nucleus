import NucleusUI

/// One entry of the developer menu.
package struct ReactDeveloperMenuItem {
    var title: String
    var action: @MainActor () -> Void
}

/// React Native's developer menu, drawn over the view running the
/// application: a panel of items above a dimmed backdrop. Choosing an item
/// closes the menu and performs it; Escape or a press outside the panel
/// closes it without choosing.
@MainActor
package final class ReactDeveloperMenu: View {
    private static let itemHeight = 32.0
    private static let panelWidth = 280.0
    private static let titleHeight = 36.0

    private let panel = View()
    private let titleLabel = Label()
    package private(set) var buttons: [Button] = []
    private let onClose: @MainActor () -> Void

    init(items: [ReactDeveloperMenuItem], onClose: @escaping @MainActor () -> Void) {
        self.onClose = onClose
        super.init()
        backgroundColor = Color(0, 0, 0, 0.4)
        panel.backgroundColor = Color(0.16, 0.16, 0.17, 1)
        panel.cornerRadius = 10
        titleLabel.text = "Developer Menu"
        titleLabel.fontSize = 13
        titleLabel.textColor = Color(0.7, 0.7, 0.72, 1)
        panel.addSubview(titleLabel)
        for item in items {
            let button = Button(title: item.title)
            button.foregroundColor = Color(1, 1, 1, 1)
            let action = item.action
            button.onPress { [weak self] _ in
                self?.close()
                action()
            }
            panel.addSubview(button)
            buttons.append(button)
        }
        addSubview(panel)
    }

    /// The titles of the menu's items, in order.
    package var itemTitles: [String] { buttons.map(\.title) }

    /// Chooses the item titled `title`, as a press on it does.
    package func choose(_ title: String) {
        buttons.first { $0.title == title }?.performPress()
    }

    package func close() {
        removeFromSuperview()
        onClose()
    }

    package override var acceptsFirstResponder: Bool { true }

    package override var drawsFocusRing: Bool { false }

    package override func layout() {
        super.layout()
        let height = Self.titleHeight + Double(buttons.count) * Self.itemHeight + 8
        let width = min(Self.panelWidth, max(0, bounds.size.width - 32))
        panel.frame = Rect(
            x: (bounds.size.width - width) / 2,
            y: max(16, (bounds.size.height - height) / 2),
            width: width, height: height)
        titleLabel.frame = Rect(x: 16, y: 10, width: width - 32, height: 18)
        for (index, button) in buttons.enumerated() {
            button.frame = Rect(
                x: 8, y: Self.titleHeight + Double(index) * Self.itemHeight,
                width: width - 16, height: Self.itemHeight)
        }
    }

    package override func handleEvent(_ event: Event) -> EventHandling {
        switch event.type {
        case .keyDown where event.keyCode == .escape:
            close()
            return .handled
        case .pointerDown where !panel.frame.contains(event.location):
            close()
            return .handled
        default:
            return super.handleEvent(event)
        }
    }
}
