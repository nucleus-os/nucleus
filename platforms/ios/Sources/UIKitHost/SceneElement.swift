internal import BitmeadowUI
internal import UIKit

@MainActor
final class SceneElement: UIAccessibilityElement {
    weak var surface: SceneSurface?
    let id: AccessibilityID

    init(_ id: AccessibilityID, surface: SceneSurface) {
        self.id = id
        self.surface = surface
        super.init(accessibilityContainer: surface)
    }
    func update(_ node: AccessibilityNodeSnapshot) {
        accessibilityLabel = node.label
        accessibilityValue = node.state.contains(.secure) ? nil : node.value
        accessibilityHint = node.description
        let r = node.frameInScene
        accessibilityFrameInContainerSpace = CGRect(
            x: r.x, y: r.y, width: r.width, height: r.height)
        var traits: UIAccessibilityTraits = []
        switch node.role {
        case .button, .toggleButton, .checkBox, .radioButton, .switchControl: traits.insert(.button)
        case .heading: traits.insert(.header)
        case .link: traits.insert(.link)
        case .image: traits.insert(.image)
        case .staticText: traits.insert(.staticText)
        case .slider, .rangeSlider: traits.insert(.adjustable)
        default: break
        }
        if !node.state.contains(.enabled) { traits.insert(.notEnabled) }
        if !node.state.isDisjoint(with: [.selected, .checked]) { traits.insert(.selected) }
        accessibilityTraits = traits
    }
    private func performAction(_ action: AccessibilityAction) -> Bool {
        guard let surface, surface.elements[id] === self, let scene = surface.connection?.scene,
            scene.activationState == .active
        else { return false }
        return scene.accessibilityTree.perform(.init(target: id, action: action))
    }
    override func accessibilityActivate() -> Bool {
        // Exploration leaves the editor alone. A successful press outside
        // it ends editing just like a tap, unless the action moved focus.
        let previous = surface?.editor.client
        if performAction(.press) {
            if let previous, let window = surface?.connection?.window,
                window.firstResponder === previous, (previous as? View)?.accessibilityID != id
            {
                _ = window.makeFirstResponder(nil)
            }
            return true
        }
        return performAction(.focus) || performAction(.select)
    }
    override func accessibilityIncrement() { _ = performAction(.increment) }
    override func accessibilityDecrement() { _ = performAction(.decrement) }
    override func accessibilityPerformEscape() -> Bool { performAction(.dismiss) }
}

extension SceneSurface {
    /// The number of native elements written by this publication.
    @discardableResult
    package func refreshAccessibility() -> Int {
        // UIKit's process accessibility state and notifications are main-actor only.
        guard let connection else { return 0 }
        let tree = connection.scene.accessibilityTree
        let speaking =
            unsafe UIAccessibility.isVoiceOverRunning && connection.scene.activationState == .active
        guard accessibilityRequested || speaking else {
            tree.discardNotifications(in: connection.window)
            return 0
        }
        let changes = tree.publish()
        var writes = 0
        var reorder =
            orderedElements == nil || changes.rootIDs != accessibilityRoots
            || !changes.removed.isEmpty || !changes.inserted.isEmpty
            || changes.notifications.contains { $0.kind == .structure }
        func exposed(_ node: AccessibilityNodeSnapshot) -> Bool {
            // UIKit owns the window. A second, full-size element for its
            // title intercepts VoiceOver exploration of every control.
            guard node.parentID != nil, node.state.contains(.visible) else { return false }
            return node.role != .group || node.label != nil || !node.actions.isEmpty
        }
        for id in changes.removed { elements[id] = nil }
        for node in changes.updated {
            let existing = elements[node.id]
            if exposed(node) != (existing != nil) {
                elements[node.id] = nil
                reorder = true
            } else if let existing {
                existing.update(node)
                writes += 1
            }
        }
        var orderChanged = false
        if reorder {
            var order: [SceneElement] = []
            func visit(_ id: AccessibilityID) {
                guard let node = tree.node(for: id), node.state.contains(.visible) else { return }
                if let element = elements[id] {
                    order.append(element)
                } else if exposed(node) {
                    let element = SceneElement(id, surface: self)
                    element.update(node)
                    writes += 1
                    elements[id] = element
                    order.append(element)
                }
                for child in node.childIDs { visit(child) }
            }
            for root in changes.rootIDs { visit(root) }
            orderChanged = orderedElements != order
            orderedElements = order
            accessibilityRoots = changes.rootIDs
        }
        guard speaking else { return writes }
        let focus = changes.notifications.last { $0.kind == .focus }?.target
        let target = focus.flatMap { elements[$0] }
        if orderChanged || target != nil {
            unsafe UIAccessibility.post(notification: .layoutChanged, argument: target)
        }
        for change in changes.notifications {
            switch change.kind {
            case .announcement, .liveRegion:
                if let message = change.announcement {
                    unsafe UIAccessibility.post(notification: .announcement, argument: message)
                }
            default: break
            }
        }
        return writes
    }
}
