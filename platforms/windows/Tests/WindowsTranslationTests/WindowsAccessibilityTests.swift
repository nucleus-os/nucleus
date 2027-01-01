// A scene's accessibility tree as UI Automation sees it: control types,
// the patterns a node's actions and state carry, properties, navigation
// between fragments, hit testing and screen geometry.

import BitmeadowUI
import Testing
import WindowsTranslation

struct WindowsAccessibilityTests {
    private static func id(_ ordinal: UInt64) -> AccessibilityID {
        AccessibilityID(context: 1, ordinal: ordinal)
    }

    private static func node(
        _ ordinal: UInt64, role: AccessibilityRole, parent: UInt64? = nil, children: [UInt64] = [],
        label: String? = nil, value: String? = nil,
        state: AccessibilityState = [.enabled, .visible], actions: Set<AccessibilityAction> = [],
        rangeValue: AccessibilityRangeValue? = nil, frame: Rect = .zero
    ) -> AccessibilityNodeSnapshot {
        AccessibilityNodeSnapshot(
            id: id(ordinal), parentID: parent.map(id), childIDs: children.map(id),
            windowID: WindowID(rawValue: 1), role: role, label: label, description: nil,
            value: value,
            state: state, actions: actions, orientation: nil, rangeValue: rangeValue,
            textSelection: nil,
            relationships: [:], frameInScene: frame, liveRegion: .off)
    }

    /// A window holding a group of two buttons, then a text field.
    private static let snapshot: AccessibilityTreeSnapshot = {
        let nodes = [
            node(
                1, role: .window, children: [2, 5], frame: Rect(x: 0, y: 0, width: 400, height: 300)
            ),
            node(
                2, role: .group, parent: 1, children: [3, 4],
                frame: Rect(x: 10, y: 10, width: 200, height: 50)),
            node(
                3, role: .button, parent: 2, label: "First", actions: [.press],
                frame: Rect(x: 10, y: 10, width: 100, height: 50)),
            node(
                4, role: .button, parent: 2, label: "Second", actions: [.press],
                frame: Rect(x: 110, y: 10, width: 100, height: 50)),
            node(
                5, role: .textField, parent: 1, value: "text",
                state: [.enabled, .visible, .focusable, .focused], actions: [.focus, .setText],
                frame: Rect(x: 10, y: 100, width: 200, height: 30)),
        ]
        return AccessibilityTreeSnapshot(
            revision: 1, rootIDs: [id(1)],
            nodes: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) }))
    }()

    @Test("Each role shows as a UI Automation control type")
    func controlTypes() {
        #expect(WindowsAccessibility.controlType(.button) == 50000)
        #expect(WindowsAccessibility.controlType(.toggleButton) == 50000)
        #expect(WindowsAccessibility.controlType(.checkBox) == 50002)
        #expect(WindowsAccessibility.controlType(.switchControl) == 50002)
        #expect(WindowsAccessibility.controlType(.textField) == 50004)
        #expect(WindowsAccessibility.controlType(.textArea) == 50004)
        #expect(WindowsAccessibility.controlType(.staticText) == 50020)
        #expect(WindowsAccessibility.controlType(.slider) == 50015)
        #expect(WindowsAccessibility.controlType(.listItem) == 50007)
        #expect(WindowsAccessibility.controlType(.window) == 50032)
        #expect(WindowsAccessibility.controlType(.tab) == 50019)
    }

    @Test("A node's actions and state choose its patterns")
    func patterns() {
        #expect(
            WindowsAccessibility.patterns(Self.node(1, role: .button, actions: [.press])) == [
                .invoke
            ])
        // A check box toggles rather than invokes.
        #expect(
            WindowsAccessibility.patterns(Self.node(1, role: .checkBox, actions: [.press])) == [
                .toggle
            ])
        #expect(WindowsAccessibility.patterns(Self.node(1, role: .textField)) == [.value])
        #expect(
            WindowsAccessibility.patterns(
                Self.node(
                    1, role: .slider, actions: [.setValue],
                    rangeValue: AccessibilityRangeValue(minimum: 0, maximum: 1, current: 0.5))) == [
                    .rangeValue
                ])
        #expect(
            WindowsAccessibility.patterns(
                Self.node(1, role: .comboBox, actions: [.press, .expand, .collapse]))
                == [.invoke, .expandCollapse])
        #expect(WindowsAccessibility.patterns(Self.node(1, role: .staticText)).isEmpty)
    }

    @Test("Properties read the node's label, state and identity")
    func properties() {
        let field = Self.snapshot.nodes[Self.id(5)]!
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.controlTypeProperty, of: field)
                == .int(50004))
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.hasKeyboardFocusProperty, of: field)
                == .bool(true))
        #expect(
            WindowsAccessibility.property(
                WindowsAccessibility.isKeyboardFocusableProperty, of: field) == .bool(true))
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.isPasswordProperty, of: field)
                == .bool(false))
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.isOffscreenProperty, of: field)
                == .bool(false))
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.automationIDProperty, of: field)
                == .string("1.5"))
        // A node without a label leaves its name to UI Automation.
        #expect(WindowsAccessibility.property(WindowsAccessibility.nameProperty, of: field) == nil)
        let button = Self.snapshot.nodes[Self.id(3)]!
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.nameProperty, of: button)
                == .string("First"))
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.isEnabledProperty, of: button)
                == .bool(true))
        let secure = Self.node(9, role: .textField, state: [.secure])
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.isPasswordProperty, of: secure)
                == .bool(true))
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.isEnabledProperty, of: secure)
                == .bool(false))
        #expect(
            WindowsAccessibility.property(WindowsAccessibility.isOffscreenProperty, of: secure)
                == .bool(true))
        // A property the projection leaves to UI Automation's default.
        #expect(WindowsAccessibility.property(30001, of: button) == nil)
        var list = Self.node(6, role: .list, children: [7])
        list.itemCount = 10_000
        var item = Self.node(7, role: .listItem, parent: 6)
        item.itemIndex = 41
        #expect(
            WindowsAccessibility.property(
                WindowsAccessibility.positionInSetProperty, of: item, parent: list) == .int(42))
        #expect(
            WindowsAccessibility.property(
                WindowsAccessibility.sizeOfSetProperty, of: item, parent: list) == .int(10_000))
        #expect(
            WindowsAccessibility.property(
                WindowsAccessibility.positionInSetProperty, of: button, parent: list) == nil)
    }

    @Test("Navigation follows the tree and stops at the window's node")
    func navigation() {
        let snapshot = Self.snapshot
        let root = Self.id(1)
        func go(_ from: UInt64, _ direction: WindowsAccessibilityDirection) -> AccessibilityID? {
            WindowsAccessibility.navigate(from: Self.id(from), direction, root: root, in: snapshot)
        }
        #expect(go(1, .firstChild) == Self.id(2))
        #expect(go(1, .lastChild) == Self.id(5))
        #expect(go(2, .firstChild) == Self.id(3))
        #expect(go(3, .nextSibling) == Self.id(4))
        #expect(go(4, .previousSibling) == Self.id(3))
        #expect(go(4, .nextSibling) == nil)
        #expect(go(2, .nextSibling) == Self.id(5))
        #expect(go(3, .parent) == Self.id(2))
        #expect(go(2, .parent) == root)
        // The window's own node has no parent or siblings in the fragment.
        #expect(go(1, .parent) == nil)
        #expect(go(1, .nextSibling) == nil)
        #expect(go(3, .firstChild) == nil)
        // A node no longer published leads nowhere.
        #expect(go(42, .parent) == nil)
    }

    @Test("A point finds the deepest node holding it, the later of overlapping siblings")
    func hitTesting() {
        let snapshot = Self.snapshot
        let root = Self.id(1)
        #expect(
            WindowsAccessibility.element(at: Point(x: 50, y: 30), root: root, in: snapshot)
                == Self.id(3))
        #expect(
            WindowsAccessibility.element(at: Point(x: 150, y: 30), root: root, in: snapshot)
                == Self.id(4))
        #expect(
            WindowsAccessibility.element(at: Point(x: 300, y: 200), root: root, in: snapshot)
                == root)
        #expect(
            WindowsAccessibility.element(at: Point(x: 500, y: 30), root: root, in: snapshot) == nil)
    }

    @Test("Focus is the focused node below the window")
    func focus() {
        #expect(WindowsAccessibility.focus(root: Self.id(1), in: Self.snapshot) == Self.id(5))
        #expect(WindowsAccessibility.focus(root: Self.id(2), in: Self.snapshot) == nil)
    }

    @Test("A runtime ID appends the node's identity to its window's")
    func runtimeID() {
        let id = AccessibilityID(context: 7, ordinal: 0x1_0000_0002)
        #expect(WindowsAccessibility.runtimeID(id) == [3, 7, 2, 1])
    }

    @Test("Scene rectangles show in screen pixels and points map back")
    func geometry() {
        let rect = WindowsAccessibility.screenRect(
            Rect(x: 30, y: 40, width: 100, height: 20), window: Point(x: 10, y: 10),
            client: (x: 200, y: 100),
            scale: 1.5)
        #expect(rect.left == 230)
        #expect(rect.top == 145)
        #expect(rect.width == 150)
        #expect(rect.height == 30)
        let point = WindowsAccessibility.scenePoint(
            x: 230, y: 145, window: Point(x: 10, y: 10), client: (x: 200, y: 100), scale: 1.5)
        #expect(point == Point(x: 30, y: 40))
    }
}
