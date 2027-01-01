extension View {
    public var isAccessibilityElement: Bool {
        get { storedAccessibilityProperties.isElement }
        set {
            guard newValue != storedAccessibilityProperties.isElement else {
                return
            }
            storedAccessibilityProperties.isElement = newValue
            recordMutation(.accessibility)
        }
    }

    public var accessibilityLabel: String? {
        get { storedAccessibilityProperties.label }
        set {
            guard newValue != storedAccessibilityProperties.label else {
                return
            }
            storedAccessibilityProperties.label = newValue
            recordMutation(.accessibility)
        }
    }

    public var accessibilityHint: String? {
        get { storedAccessibilityProperties.hint }
        set {
            guard newValue != storedAccessibilityProperties.hint else {
                return
            }
            storedAccessibilityProperties.hint = newValue
            recordMutation(.accessibility)
        }
    }

    public var accessibilityRole: AccessibilityRole? {
        get { storedAccessibilityProperties.role }
        set {
            guard newValue != storedAccessibilityProperties.role else {
                return
            }
            storedAccessibilityProperties.role = newValue
            recordMutation(.accessibility)
        }
    }

    public var accessibilityTraits: AccessibilityTraits {
        get { storedAccessibilityProperties.traits }
        set {
            guard newValue != storedAccessibilityProperties.traits else {
                return
            }
            storedAccessibilityProperties.traits = newValue
            recordMutation(.accessibility)
        }
    }

    public var accessibilityChildren: [any Accessible]? {
        get { storedAccessibilityChildren }
        set {
            storedAccessibilityChildren = newValue
            for reader in uiContext.semanticReaders { reader.tree?.invalidateChildren(id) }
            recordMutation(.accessibility)
        }
    }

    public var accessibilityProperties: AccessibilityProperties {
        get { storedAccessibilityProperties }
        set {
            guard newValue != storedAccessibilityProperties else { return }
            storedAccessibilityProperties = newValue
            recordMutation(.accessibility)
        }
    }

    public var accessibilityVirtualChildrenProvider:
        (@MainActor () -> [AccessibilityVirtualElement])?
    {
        get { storedAccessibilityVirtualChildrenProvider }
        set {
            storedAccessibilityVirtualChildrenProvider = newValue
            recordMutation(.accessibility)
        }
    }

    public func setAccessibilityAction(
        _ action: AccessibilityAction,
        handler:
            @escaping @MainActor (AccessibilityActionRequest) -> Bool
    ) {
        storedAccessibilityActions[action] = handler
        recordMutation(.accessibility)
    }

    public func clearAccessibilityAction(_ action: AccessibilityAction) {
        guard storedAccessibilityActions[action] != nil else { return }
        storedAccessibilityActions[action] = nil
        recordMutation(.accessibility)
    }

    public func postAccessibilityAnnouncement(
        _ announcement: String,
        priority: AccessibilityLiveRegion = .polite
    ) {
        guard !announcement.isEmpty, let window else { return }
        window.windowScene?.accessibilityTree.post(
            AccessibilityNotification(
                kind: priority == .assertive ? .announcement : .liveRegion,
                target: accessibilityID,
                announcement: announcement), in: window, source: self)
    }
}
