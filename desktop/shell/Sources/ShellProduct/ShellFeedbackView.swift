package import BitmeadowUI

/// Shell-owned transient feedback presented on a privileged layer surface.
@MainActor
package final class ShellFeedbackView: View {
    package let backgroundEffectView: VisualEffectView
    package let titleLabel: Label
    private var shortcuts: ShortcutList?
    private var actionButtons: [Button] = []
    /// Escape was pressed.
    package var onDismiss: (() -> Void)?

    package override var acceptsFirstResponder: Bool { true }
    package override var drawsFocusRing: Bool { false }

    package override func handleEvent(_ event: Event) -> EventHandling {
        guard event.type == .keyDown, event.keyCode == .escape, let onDismiss else {
            return .notHandled
        }
        onDismiss()
        return .handled
    }

    package override init() {
        backgroundEffectView = VisualEffectView(
            material: .popover,
            state: .active,
            cornerRadius: 14)
        titleLabel = Label("")
        super.init()
        addSubview(backgroundEffectView)
        addSubview(titleLabel)
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        isAccessibilityElement = true
        accessibilityRole = .window
    }

    package func showHotkeys(_ bindings: [(keys: String, action: String)]) {
        removeActionButtons()
        shortcuts?.removeFromSuperview()
        let list = ShortcutList(bindings)
        shortcuts = list
        addSubview(list)
        titleLabel.text = "Bitmeadow Keybindings"
        accessibilityLabel = "Keyboard shortcuts"
        accessibilityChildren = [titleLabel] + list.rows.arrangedSubviews
        setNeedsLayout()
    }

    package func showWindowMenu(
        capabilities: UInt32,
        perform: @escaping @MainActor (UInt32) -> Void
    ) {
        removeActionButtons()
        titleLabel.text = "Window"
        shortcuts?.removeFromSuperview()
        shortcuts = nil
        let commands: [(UInt32, String, UInt32)] = [
            (1, "Minimize", 1 << 1),
            (2, "Zoom", 1 << 2),
            (4, "Move", 1 << 4),
            (5, "Resize", 1 << 5),
            (3, "Enter Full Screen", 1 << 3),
            (0, "Close", 1 << 0),
        ]
        for (verb, title, requiredCapability) in commands
        where capabilities & requiredCapability != 0 {
            let button = Button(title: title)
            button.onPress { _ in perform(verb) }
            addSubview(button)
            actionButtons.append(button)
        }
        accessibilityLabel = "Window menu"
        accessibilityChildren = [titleLabel] + actionButtons
        setNeedsLayout()
    }

    package override func layout() {
        backgroundEffectView.frame = bounds
        let inset = 16.0
        titleLabel.frame = Rect(
            x: inset,
            y: inset,
            width: max(0, bounds.size.width - inset * 2),
            height: 24)
        if let shortcuts {
            shortcuts.layoutDirection = layoutDirection
            shortcuts.frame = Rect(
                x: inset,
                y: 48,
                width: max(0, bounds.size.width - inset * 2),
                height: max(0, bounds.size.height - 64))
        } else {
            var y = 48.0
            for button in actionButtons {
                button.frame = Rect(
                    x: inset,
                    y: y,
                    width: max(0, bounds.size.width - inset * 2),
                    height: 30)
                y += 34
            }
        }
    }

    private func removeActionButtons() {
        for button in actionButtons {
            button.removeFromSuperview()
        }
        actionButtons.removeAll(keepingCapacity: true)
    }
}

/// This list owns the leading edge of every action in its rows. Neither
/// a second overlay nor a neighboring window participates in the guide.
@MainActor
private final class ShortcutList: ScrollView {
    let rows = View(flow: .column, alignment: .stretch)
    private let keyLabels: [Label]
    private static let spacing = 12.0

    init(_ bindings: [(keys: String, action: String)]) {
        keyLabels = bindings.map { Label($0.keys) }
        super.init()
        scrollableAxes = .vertical
        for (keys, binding) in zip(keyLabels, bindings) {
            let action = Label(binding.action)
            for label in [keys, action] {
                label.font = .systemFont(ofSize: 13)
                label.numberOfLines = 20
                label.lineBreakMode = .byWordWrapping
            }
            keys.layoutStyle.shrink = 0
            action.layoutStyle.grow = 1
            action.layoutStyle.basis = .points(0)
            let row = View(flow: .row, gap: Self.spacing, alignment: .firstBaseline)
            row.layoutStyle.minHeight = .points(20)
            row.replaceArrangedSubviews(with: [keys, action])
            row.isAccessibilityElement = true
            row.accessibilityRole = .staticText
            row.accessibilityLabel = "\(binding.keys) — \(binding.action)"
            row.accessibilityChildren = []
            rows.addArrangedSubview(row)
        }
        documentView = rows
    }

    override var environmentDependencies: UIEnvironmentChanges {
        super.environmentDependencies.union(.textScale)
    }

    override func environmentDidChange(_ changes: UIEnvironmentChanges) {
        super.environmentDidChange(changes)
        if changes.contains(.textScale) { setNeedsLayout() }
    }

    override func layout() {
        let width = bounds.size.width
        let longest = keyLabels.reduce(0.0) { max($0, $1.intrinsicContentSize.width) }
        let keyWidth = min(longest, max(0, width - Self.spacing) / 2)
        for label in keyLabels where label.layoutStyle.width != .points(keyWidth) {
            label.layoutStyle.width = .points(keyWidth)
        }
        rows.layoutDirection = layoutDirection
        let size = rows.measure(LayoutConstraints(minWidth: width, maxWidth: width))
        rows.arrange(in: Rect(origin: .zero, size: size))
        super.layout()
    }
}
