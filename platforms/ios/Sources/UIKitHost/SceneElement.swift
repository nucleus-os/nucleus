internal import NucleusUI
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
        performAction(.press) || performAction(.focus) || performAction(.select)
    }
    override func accessibilityIncrement() { _ = performAction(.increment) }
    override func accessibilityDecrement() { _ = performAction(.decrement) }
    override func accessibilityPerformEscape() -> Bool { performAction(.dismiss) }
}

extension SceneSurface {
    package func refreshAccessibility() {
        // UIKit's process accessibility state and notifications are main-actor only.
        let speaking = unsafe UIAccessibility.isVoiceOverRunning
        guard accessibilityRequested || speaking,
            let tree = connection?.scene.accessibilityTree
        else { return }
        let changes = tree.publish()
        guard !changes.isEmpty || orderedElements == nil else { return }
        let snapshot = tree.snapshot
        var live: [AccessibilityID: SceneElement] = [:]
        var order: [SceneElement] = []
        func visit(_ id: AccessibilityID) {
            guard let node = snapshot.nodes[id], node.state.contains(.visible) else { return }
            if ![.window, .application, .group].contains(node.role) || node.label != nil
                || !node.actions.isEmpty
            {
                let element = elements[id] ?? SceneElement(id, surface: self)
                element.update(node)
                order.append(element)
                live[id] = element
            }
            for child in node.childIDs { visit(child) }
        }
        for root in snapshot.rootIDs { visit(root) }
        elements = live
        orderedElements = order
        guard speaking else { return }
        for change in changes.notifications {
            switch change.kind {
            case .focus:
                unsafe UIAccessibility.post(
                    notification: .layoutChanged, argument: change.target.flatMap { live[$0] })
            case .announcement, .liveRegion:
                if let message = change.announcement {
                    unsafe UIAccessibility.post(notification: .announcement, argument: message)
                }
            default: break
            }
        }
    }
}
