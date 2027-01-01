// A scene's accessibility tree as UI Automation sees it. The window's own
// node is the fragment root its HWND hosts; every node below it is a
// fragment. Each answer here is read from one published snapshot, so the
// provider answers UI Automation from any thread without the main actor.

#if os(Windows)
package import BitmeadowUI

/// The UI Automation control patterns the host implements.
package enum WindowsAccessibilityPattern: Int32, Sendable, CaseIterable {
    case invoke = 10000
    case value = 10002
    case rangeValue = 10003
    case expandCollapse = 10005
    case toggle = 10015
}

/// UI Automation's `NavigateDirection`.
package enum WindowsAccessibilityDirection: Int32, Sendable {
    case parent = 0
    case nextSibling = 1
    case previousSibling = 2
    case firstChild = 3
    case lastChild = 4
}

/// A property value, as UI Automation carries it in a VARIANT.
package enum WindowsAccessibilityValue: Sendable, Equatable {
    case int(Int32)
    case bool(Bool)
    case string(String)
}

package enum WindowsAccessibility {
    /// `UiaAppendRuntimeId`: UI Automation prefixes a fragment's runtime ID
    /// with its host window's.
    package static let appendRuntimeID: Int32 = 3

    // UIA_*PropertyId.
    package static let controlTypeProperty: Int32 = 30003
    package static let nameProperty: Int32 = 30005
    package static let hasKeyboardFocusProperty: Int32 = 30008
    package static let isKeyboardFocusableProperty: Int32 = 30009
    package static let isEnabledProperty: Int32 = 30010
    package static let automationIDProperty: Int32 = 30011
    package static let helpTextProperty: Int32 = 30013
    package static let isControlElementProperty: Int32 = 30016
    package static let isContentElementProperty: Int32 = 30017
    package static let isPasswordProperty: Int32 = 30019
    package static let isOffscreenProperty: Int32 = 30022
    package static let frameworkIDProperty: Int32 = 30024
    package static let orientationProperty: Int32 = 30023
    package static let positionInSetProperty: Int32 = 30152
    package static let sizeOfSetProperty: Int32 = 30153

    /// The `UIA_*ControlTypeId` a role shows as.
    package static func controlType(_ role: AccessibilityRole) -> Int32 {
        switch role {
        case .application, .window, .dialog, .alert: 50032  // Window
        case .group, .radioGroup, .popover: 50026  // Group
        case .button, .toggleButton: 50000  // Button
        case .checkBox, .switchControl: 50002  // CheckBox
        case .radioButton: 50013  // RadioButton
        case .slider, .rangeSlider: 50015  // Slider
        case .progressIndicator: 50012  // ProgressBar
        case .separator: 50038  // Separator
        case .staticText, .heading: 50020  // Text
        case .textField, .textArea: 50004  // Edit
        case .image: 50006  // Image
        case .link: 50005  // Hyperlink
        case .list: 50008  // List
        case .listItem: 50007  // ListItem
        case .grid: 50036  // Table
        case .gridCell: 50029  // DataItem
        case .menu: 50009  // Menu
        case .menuItem: 50011  // MenuItem
        case .tabList: 50018  // Tab
        case .tab: 50019  // TabItem
        case .comboBox: 50003  // ComboBox
        }
    }

    /// The patterns a node supports: what its actions and state can carry.
    package static func patterns(_ node: AccessibilityNodeSnapshot) -> Set<
        WindowsAccessibilityPattern
    > {
        var patterns: Set<WindowsAccessibilityPattern> = []
        let toggles: Set<AccessibilityRole> = [.checkBox, .switchControl, .toggleButton]
        if toggles.contains(node.role) {
            if node.actions.contains(.press) { patterns.insert(.toggle) }
        } else if node.actions.contains(.press) {
            patterns.insert(.invoke)
        }
        if node.rangeValue != nil {
            patterns.insert(.rangeValue)
        } else if node.value != nil || node.actions.contains(.setText)
            || [.textField, .textArea].contains(node.role)
        {
            patterns.insert(.value)
        }
        if node.actions.contains(.expand) || node.actions.contains(.collapse) {
            patterns.insert(.expandCollapse)
        }
        return patterns
    }

    /// A property UI Automation asks a node for, or nil for one it leaves
    /// to its default. `parent` is the node's own, which holds the size of
    /// the set an item belongs to.
    package static func property(
        _ id: Int32, of node: AccessibilityNodeSnapshot, parent: AccessibilityNodeSnapshot? = nil
    ) -> WindowsAccessibilityValue? {
        switch id {
        case controlTypeProperty: .int(controlType(node.role))
        case nameProperty: node.label.map { .string($0) }
        case helpTextProperty: node.description.map { .string($0) }
        case automationIDProperty: .string("\(node.id.context).\(node.id.ordinal)")
        case hasKeyboardFocusProperty: .bool(node.state.contains(.focused))
        case isKeyboardFocusableProperty: .bool(node.state.contains(.focusable))
        case isEnabledProperty: .bool(node.state.contains(.enabled))
        case isPasswordProperty: .bool(node.state.contains(.secure))
        case isOffscreenProperty: .bool(!node.state.contains(.visible))
        case isControlElementProperty, isContentElementProperty: .bool(true)
        case frameworkIDProperty: .string("Bitmeadow")
        // OrientationType: 1 horizontal, 2 vertical.
        case orientationProperty: node.orientation.map { .int($0 == .horizontal ? 1 : 2) }
        case positionInSetProperty: node.itemIndex.map { .int(Int32(clamping: $0 + 1)) }
        case sizeOfSetProperty:
            node.itemIndex == nil ? nil : parent?.itemCount.map { .int(Int32(clamping: $0)) }
        default: nil
        }
    }

    /// A fragment's runtime ID, after `appendRuntimeID`.
    package static func runtimeID(_ id: AccessibilityID) -> [Int32] {
        [
            appendRuntimeID, Int32(bitPattern: id.context),
            Int32(truncatingIfNeeded: id.ordinal), Int32(truncatingIfNeeded: id.ordinal >> 32),
        ]
    }

    /// The node `direction` leads to from `id`, or nil where the tree ends.
    /// The root has no parent and no siblings within the window.
    package static func navigate(
        from id: AccessibilityID, _ direction: WindowsAccessibilityDirection,
        root: AccessibilityID, in snapshot: AccessibilityTreeSnapshot
    ) -> AccessibilityID? {
        guard let node = snapshot.nodes[id] else { return nil }
        switch direction {
        case .parent:
            return id == root ? nil : node.parentID
        case .firstChild:
            return node.childIDs.first { snapshot.nodes[$0] != nil }
        case .lastChild:
            return node.childIDs.last { snapshot.nodes[$0] != nil }
        case .nextSibling, .previousSibling:
            guard id != root, let parent = node.parentID.flatMap({ snapshot.nodes[$0] }),
                let index = parent.childIDs.firstIndex(of: id)
            else { return nil }
            let siblings =
                direction == .nextSibling
                ? Array(parent.childIDs[(index + 1)...])
                : parent.childIDs[..<index].reversed()
            return siblings.first { snapshot.nodes[$0] != nil }
        }
    }

    /// The deepest node below `root` whose frame holds `point`, both in
    /// scene points; later siblings draw above earlier ones.
    package static func element(
        at point: Point, root: AccessibilityID, in snapshot: AccessibilityTreeSnapshot
    ) -> AccessibilityID? {
        guard let node = snapshot.nodes[root], node.frameInScene.contains(point) else { return nil }
        for child in node.childIDs.reversed() {
            if let hit = element(at: point, root: child, in: snapshot) { return hit }
        }
        return root
    }

    /// The focused node below `root`, if any.
    package static func focus(root: AccessibilityID, in snapshot: AccessibilityTreeSnapshot)
        -> AccessibilityID?
    {
        guard let node = snapshot.nodes[root] else { return nil }
        for child in node.childIDs {
            guard let childNode = snapshot.nodes[child] else { continue }
            if childNode.state.contains(.focused) { return child }
            if let focused = focus(root: child, in: snapshot) { return focused }
        }
        return nil
    }

    /// A scene rectangle in screen pixels, for a client area whose origin
    /// shows at `client` and whose window starts at `window` in the scene.
    package static func screenRect(
        _ rect: Rect, window: Point, client: (x: Int32, y: Int32), scale: Double
    ) -> (left: Double, top: Double, width: Double, height: Double) {
        (
            Double(client.x) + (rect.x - window.x) * scale,
            Double(client.y) + (rect.y - window.y) * scale,
            rect.width * scale, rect.height * scale
        )
    }

    /// A screen pixel as a scene point; the inverse of `screenRect`.
    package static func scenePoint(
        x: Double, y: Double, window: Point, client: (x: Int32, y: Int32), scale: Double
    ) -> Point {
        Point(
            x: window.x + (x - Double(client.x)) / scale,
            y: window.y + (y - Double(client.y)) / scale)
    }
}
#endif
