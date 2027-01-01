#if canImport(Tracy)
internal import Tracy
#endif

package struct AccessibilityPublicationMetrics: Sendable, Equatable {
    package var nodesVisited: UInt64 = 0
    package var cachedSubtreesReused: UInt64 = 0
    package var nodesInserted: UInt64 = 0
    package var nodesUpdated: UInt64 = 0
    package var nodesRemoved: UInt64 = 0
    package var eventsEmitted: UInt64 = 0
    package var entriesMerged: UInt64 = 0
    package var idsSorted: UInt64 = 0
    package var nodesCompared: UInt64 = 0
    package var nodesCopied: UInt64 = 0

    package init() {}
}

@MainActor
public final class AccessibilityTree: ~Sendable {
    private typealias ActionHandler =
        @MainActor (AccessibilityActionRequest) -> Bool

    private struct SubtreeResult {
        var roots: [AccessibilityID]
        var nodes: [AccessibilityID: AccessibilityNodeSnapshot]
        var handlers: [AccessibilityID: ActionHandler]

        static var empty: SubtreeResult {
            SubtreeResult(roots: [], nodes: [:], handlers: [:])
        }
    }

    /// A collection the tree reached, for items the snapshot leaves out.
    private struct CollectionReference {
        weak var view: View?
        var parentID: AccessibilityID?

        @MainActor var collection: (any AccessibilityCollection)? {
            view?.accessibilityCollection
        }
    }

    /// Local membership only. The parent can differ from the visual parent.
    @MainActor private final class Branch {
        let id: ViewID
        weak var view: View?
        weak var parent: Branch?
        var children: [Branch] = []
        var affected: [Branch] = []
        var roots: [AccessibilityID] = []
        var virtualRoots: [AccessibilityID] = []
        var virtualIDs: [AccessibilityID] = []
        var element: AccessibilityID?
        var generation = ViewDirtyGenerations()
        var attachment: UInt64?
        var hidden = false
        var visited: UInt64 = 0
        var marked = false
        var changed = false
        var membershipChanged = false

        init(_ view: View) {
            id = view.id
            self.view = view
        }
    }

    private struct Record {
        var node: AccessibilityNodeSnapshot
        var action: ActionHandler?
    }

    private struct WindowInput: Equatable {
        var id: WindowID
        var frame: Rect
        var title: String
        var role: AccessibilityRole
        var state: AccessibilityState
        var root: ViewID?
        var attachment: UInt64?
    }

    private struct Pending {
        weak var window: Window?
        weak var source: View?
        let attachment: UInt64?
        let notification: AccessibilityNotification
    }

    private weak var scene: WindowScene?
    private var inputs: [WindowInput] = []
    private var pending: [Pending] = []
    private var wakeScheduled = false
    /// Hosts can publish a standalone announcement without requesting a frame.
    package var onNotificationsPending: (@MainActor () -> Void)? {
        didSet { if onNotificationsPending == nil { pending.removeAll() } }
    }

    func post(_ notification: AccessibilityNotification, in window: Window, source: View? = nil) {
        guard window.isVisible, window.windowScene === scene else { return }
        // A reader observes one final focus per window. Deduplicating by
        // target alone would report A → B → A as A → B.
        if notification.kind == .focus {
            pending.removeAll { $0.window === window && $0.notification.kind == .focus }
        }
        if pending.count == 64 { pending.removeFirst() }
        pending.append(
            Pending(
                window: window, source: source,
                attachment: source?.attachmentGeneration, notification: notification))
        guard !wakeScheduled, onNotificationsPending != nil else { return }
        wakeScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            wakeScheduled = false
            if !pending.isEmpty { onNotificationsPending?() }
        }
    }

    package func discardNotifications(in window: Window) {
        pending.removeAll { $0.window === window }
    }

    private func takeNotifications() -> [AccessibilityNotification] {
        guard !pending.isEmpty else { return [] }
        defer { pending.removeAll(keepingCapacity: true) }
        return pending.compactMap {
            guard let window = $0.window, window.windowScene === scene, window.isVisible,
                $0.attachment == $0.source?.attachmentGeneration,
                $0.attachment == nil || $0.source?.window === window
            else { return nil }
            return $0.notification
        }
    }
    private var exclusions: [Rect] = []
    private var branches: [ViewID: Branch] = [:]
    private var dirty: Set<ViewID> = []
    private var membership: Set<ViewID> = []
    private var retired: [Branch] = []
    private var pass: UInt64 = 0
    private var collections: [ViewID: CollectionReference] = [:]
    private var records: [AccessibilityID: Record] = [:]
    private var writes: [Record] = []
    private var removals: Set<AccessibilityID> = []
    private var revision: UInt64 = 0
    private var roots: [AccessibilityID] = []
    private var flat: AccessibilityTreeSnapshot?
    /// A stable value for readers that need the entire published scene.
    /// Delta consumers can keep prior values without copying the live table.
    public var snapshot: AccessibilityTreeSnapshot {
        if let flat { return flat }
        let value = AccessibilityTreeSnapshot(
            revision: revision, rootIDs: roots,
            nodes: records.mapValues(\.node))
        flat = value
        return value
    }
    var retainedBranchCount: Int { branches.count }
    func invalidate(_ id: ViewID) {
        if branches[id] != nil { dirty.insert(id) }
    }
    func invalidateChildren(_ id: ViewID) {
        if branches[id] != nil {
            membership.insert(id)
            dirty.insert(id)
        }
    }
    package private(set) var lastMetrics =
        AccessibilityPublicationMetrics()
    private var currentMetrics = AccessibilityPublicationMetrics()

    package init(scene: WindowScene) {
        self.scene = scene
    }

    func disconnect() {
        onNotificationsPending = nil
        scene?.uiContext.semanticReaders.removeAll { $0.tree == nil || $0.tree === self }
        branches.removeAll()
        dirty.removeAll()
        membership.removeAll()
        if !records.isEmpty {
            _ = snapshot
            removals.formUnion(records.keys)
        }
        records.removeAll()
        collections.removeAll()
        // Retain the last snapshot until the adapter consumes its removals.
    }

    /// Publish a stable flat snapshot and the smallest semantic diff from the
    /// preceding publication.
    ///
    /// Clean branches retain their published records. A geometry change
    /// on an ancestor rebuilds descendant frames, but an unrelated value or
    /// selection change does not walk clean sibling subtrees.
    @discardableResult
    public func publish() -> AccessibilityTreeUpdate {
        #if canImport(Tracy)
        let traceZone = Trace.beginZone(
            "bitmeadow.accessibility.publish", color: Trace.Color.blue)
        defer { traceZone.end() }
        #endif
        currentMetrics = AccessibilityPublicationMetrics()
        guard let scene else {
            return AccessibilityTreeUpdate(
                revision: revision, rootIDs: [], inserted: [], updated: [],
                removed: [], notifications: [])
        }
        if pass == 0 && scene.activationState != .disconnected {
            scene.uiContext.semanticReaders.removeAll { $0.tree == nil }
            scene.uiContext.semanticReaders.append(.init(tree: self))
        }
        pass += 1
        let windows = scene.windows.filter(\.isVisible)
        let nextInputs = windows.map { window in
            WindowInput(
                id: window.id, frame: window.frame, title: window.title,
                role: windowAccessibilityRole(window), state: windowState(window),
                root: window.root?.id, attachment: window.root?.attachmentGeneration)
        }
        var notifications = takeNotifications()
        let exclusionsChanged = exclusions != scene.insets.displayExclusions
        var rootIDs = roots
        if inputs != nextInputs || exclusionsChanged || !dirty.isEmpty {
            exclusions = scene.insets.displayExclusions
            markPaths()
            rootIDs = windows.map(\.accessibilityID)
            for (i, input) in inputs.enumerated() {
                let next = nextInputs.first { $0.id == input.id }
                if next == nil { removals.insert(roots[i]) }
                if next?.root != input.root, let id = input.root, let old = branches[id] {
                    retired.append(old)
                }
            }
            for (window, input) in zip(windows, nextInputs) {
                let old = inputs.first { $0.id == window.id }
                let root = window.root.map { branch(for: $0) }
                let changed =
                    root.map {
                        visit(
                            $0, parent: nil, parentID: window.accessibilityID, window: window,
                            inherited: exclusionsChanged || old?.root != input.root
                                || old?.attachment != input.attachment || old?.frame != input.frame)
                    } ?? false
                if old != input || changed {
                    let node = AccessibilityNodeSnapshot(
                        id: window.accessibilityID,
                        parentID: nil, childIDs: root?.roots ?? [], windowID: window.id,
                        role: input.role, label: input.title.isEmpty ? nil : input.title,
                        description: nil, value: nil, state: input.state, actions: [],
                        orientation: nil, rangeValue: nil, textSelection: nil, relationships: [:],
                        frameInScene: window.frame, liveRegion: .off)
                    writes.append(Record(node: node))
                }
            }
            inputs = nextInputs
            // Reparenting may have visited a displaced branch under a new owner.
            for old in retired { retire(old) }
            retired.removeAll(keepingCapacity: true)
        } else {
            currentMetrics.nodesVisited = UInt64(windows.count)
            currentMetrics.cachedSubtreesReused = UInt64(windows.count)
        }

        var inserted: [AccessibilityNodeSnapshot] = []
        var updated: [AccessibilityNodeSnapshot] = []
        for record in writes {
            let id = record.node.id
            if !removals.isEmpty { removals.remove(id) }
            if let old = records[id] {
                currentMetrics.nodesCompared += 1
                if old.node != record.node { updated.append(record.node) }
            } else {
                inserted.append(record.node)
            }
        }
        inserted.sort { $0.id < $1.id }
        updated.sort { $0.id < $1.id }
        let removed = removals.sorted()
        currentMetrics.idsSorted = UInt64(inserted.count + updated.count + removed.count)
        for node in updated {
            appendDerivedNotifications(from: records[node.id]!.node, to: node, into: &notifications)
        }
        for node in inserted { notifications.append(.init(kind: .structure, target: node.id)) }
        for id in removed { notifications.append(.init(kind: .structure, target: id)) }
        notifications = deduplicated(notifications)
        currentMetrics.nodesInserted = UInt64(inserted.count)
        currentMetrics.nodesUpdated = UInt64(updated.count)
        currentMetrics.nodesRemoved = UInt64(removed.count)
        currentMetrics.eventsEmitted = UInt64(notifications.count)

        let nodesChanged = !inserted.isEmpty || !updated.isEmpty || !removed.isEmpty
        if nodesChanged { flat = nil }
        if nodesChanged || !notifications.isEmpty || roots != rootIDs {
            revision += 1
            roots = rootIDs
            flat?.revision = revision
            flat?.rootIDs = roots
        }
        for id in removed { records[id] = nil }
        if records.isEmpty { records.reserveCapacity(writes.count) }
        for record in writes { records[record.node.id] = record }
        currentMetrics.nodesCopied = UInt64(writes.count)
        writes.removeAll(keepingCapacity: writes.capacity <= max(64, 2 * records.count))
        removals.removeAll(keepingCapacity: true)
        lastMetrics = currentMetrics
        publishMetrics(lastMetrics)
        return AccessibilityTreeUpdate(
            revision: revision, rootIDs: roots, inserted: inserted,
            updated: updated, removed: removed, notifications: notifications)
    }

    private func markPaths() {
        // Consume before calling providers. Mutations during traversal belong
        // to the next publication even when they affect the same owner.
        for id in dirty {
            guard var branch = branches[id] else { continue }
            branch.changed = true
            branch.membershipChanged = membership.contains(id)
            while !branch.marked {
                branch.marked = true
                guard let parent = branch.parent else { break }
                parent.affected.append(branch)
                branch = parent
            }
        }
        dirty.removeAll(keepingCapacity: true)
        membership.removeAll(keepingCapacity: true)
    }

    private func branch(for view: View) -> Branch {
        if let existing = branches[view.id] { return existing }
        let branch = Branch(view)
        branches[view.id] = branch
        return branch
    }

    private func retire(_ branch: Branch) {
        guard branch.visited != pass, branches.removeValue(forKey: branch.id) != nil else { return }
        if let id = branch.element { removals.insert(id) }
        removals.formUnion(branch.virtualIDs)
        collections[branch.id] = nil
        for child in branch.children { retire(child) }
    }

    /// The element `id` names, including a collection item the snapshot
    /// leaves out.
    package func node(for id: AccessibilityID) -> AccessibilityNodeSnapshot? {
        if let record = records[id] { return record.node }
        guard let item = unpublishedItem(id) else { return nil }
        return item.nodes[id]
    }

    /// The identities of every item of the virtualized collection `id`.
    package func itemIDs(of id: AccessibilityID) -> [AccessibilityID] {
        guard let collection = collection(id) else { return [] }
        return (0..<collection.accessibilityItemCount).map(collection.accessibilityItemID)
    }

    /// The identity of item `index` of the virtualized collection `id`.
    package func itemID(at index: Int, of id: AccessibilityID) -> AccessibilityID? {
        guard let collection = collection(id),
            (0..<collection.accessibilityItemCount).contains(index)
        else { return nil }
        return collection.accessibilityItemID(at: index)
    }

    /// The identities of the selected items of the virtualized collection `id`.
    package func selectedItemIDs(of id: AccessibilityID) -> [AccessibilityID] {
        guard let collection = collection(id) else { return [] }
        return collection.selectedAccessibilityItems.map(collection.accessibilityItemID)
    }

    private func collection(_ id: AccessibilityID) -> (any AccessibilityCollection)? {
        guard records[id]?.node.itemCount != nil else { return nil }
        return collections.values.first { $0.view?.accessibilityID == id }?.collection
    }

    /// Describe an item no snapshot holds, from the collection it is in now.
    private func unpublishedItem(_ id: AccessibilityID) -> SubtreeResult? {
        for reference in collections.values {
            guard let collection = reference.collection, let window = collection.window,
                window.isVisible, window.windowScene === scene,
                let index = collection.accessibilityItemIndex(of: id)
            else { continue }
            return build(
                virtual: collection.accessibilityElement(at: index), owner: collection,
                parentID: reference.parentID, window: window, itemIndex: index)
        }
        return nil
    }

    /// Invoke an action against the currently published semantic identity.
    ///
    /// Adapters marshal requests onto the main actor and call this method; stale
    /// IDs fail normally after their element leaves the latest snapshot.
    @discardableResult
    public func perform(_ request: AccessibilityActionRequest) -> Bool {
        guard let scene, scene.activationState != .disconnected else { return false }
        if let record = records[request.target] {
            guard record.node.actions.contains(request.action),
                let handler = record.action
            else { return false }
            return handler(request)
        }
        guard let item = unpublishedItem(request.target),
            item.nodes[request.target]?.actions.contains(request.action) == true,
            let handler = item.handlers[request.target]
        else { return false }
        return handler(request)
    }

    /// Returns whether the ordered IDs contributed to the parent changed.
    private func visit(
        _ branch: Branch, parent: Branch?, parentID: AccessibilityID,
        window: Window, inherited: Bool
    ) -> Bool {
        guard let view = branch.view else { return false }
        currentMetrics.nodesVisited += 1
        let replaced = branch.attachment != view.attachmentGeneration || branch.parent !== parent
        branch.visited = pass
        guard inherited || replaced || branch.marked else {
            currentMetrics.cachedSubtreesReused += 1
            return false
        }
        let own = inherited || replaced || branch.changed
        let inheritedOnly = inherited && !replaced && !branch.changed
        let previous = branch.generation
        let generation = view.dirtyGenerations
        let moved =
            inherited || replaced || previous.geometry != generation.geometry
            || previous.transform != generation.transform
            || previous.scrolling != generation.scrolling
        let hidden = view.isHidden
        let reconcile =
            replaced || branch.membershipChanged || hidden != branch.hidden
            || previous.structure != generation.structure
        let oldElement = branch.element
        let isElement =
            !hidden && view.isAccessibilityElement
            && (exclusions.isEmpty || !excluded(sceneFrame(of: view, in: window)))
        let element = isElement ? view.accessibilityID : nil
        let semanticParent = element ?? parentID
        branch.parent = parent
        branch.attachment = view.attachmentGeneration
        branch.hidden = hidden
        branch.generation = generation
        branch.changed = false
        branch.membershipChanged = false
        branch.marked = false
        if oldElement != element, let oldElement { removals.insert(oldElement) }
        branch.element = element
        if reconcile {
            retired.append(contentsOf: branch.children)
            if hidden {
                branch.children = []
            } else if let explicit = view.storedAccessibilityChildren {
                branch.children = explicit.compactMap { ($0 as? View).map(self.branch(for:)) }
            } else {
                branch.children = view.childViews.map(self.branch(for:))
            }
        }
        let propagate = moved || oldElement != element
        var orderChanged = reconcile || oldElement != element
        for child in (reconcile || propagate ? branch.children : branch.affected) {
            if visit(
                child, parent: branch, parentID: semanticParent, window: window,
                inherited: propagate)
            {
                orderChanged = true
            }
        }
        branch.affected.removeAll(keepingCapacity: true)
        guard own || orderChanged else { return false }

        let collection = hidden ? nil : view.accessibilityCollection
        // A moved ancestor changes scene coordinates, but leaves local
        // properties and the attachment's actions intact.
        if inheritedOnly, !orderChanged, collection == nil,
            view.storedAccessibilityVirtualChildrenProvider == nil
        {
            if let element, var record = records[element] {
                record.node.frameInScene = sceneFrame(of: view, in: window)
                record.node.windowID = window.id
                record.node.parentID = parentID
                writes.append(record)
            }
            return false
        }
        if let collection {
            collections[view.id] = CollectionReference(view: collection, parentID: semanticParent)
        } else if !collections.isEmpty {
            collections[view.id] = nil
        }

        if !branch.virtualIDs.isEmpty || !branch.virtualRoots.isEmpty || collection != nil
            || view.storedAccessibilityVirtualChildrenProvider != nil
        {
            removals.formUnion(branch.virtualIDs)
            branch.virtualIDs.removeAll(keepingCapacity: true)
            var virtualRoots: [AccessibilityID] = []
            func include(_ result: SubtreeResult) {
                virtualRoots += result.roots
                for (id, node) in result.nodes {
                    branch.virtualIDs.append(id)
                    writes.append(Record(node: node, action: result.handlers[id]))
                }
            }
            if !hidden {
                for virtual in view.storedAccessibilityVirtualChildrenProvider?() ?? [] {
                    include(
                        build(
                            virtual: virtual, owner: view, parentID: semanticParent, window: window)
                    )
                }
            }
            if let collection {
                for index in collection.describedAccessibilityItems {
                    include(
                        build(
                            virtual: collection.accessibilityElement(at: index),
                            owner: view, parentID: semanticParent, window: window, itemIndex: index)
                    )
                }
            }
            if branch.virtualRoots != virtualRoots { orderChanged = true }
            branch.virtualRoots = virtualRoots
        }
        let childRoots: [AccessibilityID]
        if orderChanged {
            childRoots = branch.children.flatMap(\.roots) + branch.virtualRoots
        } else if let element {
            childRoots = records[element]?.node.childIDs ?? []
        } else {
            return false
        }

        let oldRoots = branch.roots
        if isElement {
            let properties = resolvedProperties(for: view)
            let actions = actions(for: view)
                .union(view.storedAccessibilityActions.keys)
            let node = AccessibilityNodeSnapshot(
                id: view.accessibilityID,
                parentID: parentID,
                childIDs: childRoots,
                windowID: window.id,
                role: properties.role ?? .group,
                label: resolvedLabel(for: view, properties: properties),
                description: properties.description ?? properties.hint,
                value: secureValue(for: view, properties: properties),
                state: state(for: view, properties: properties),
                actions: actions,
                orientation: resolvedOrientation(
                    for: view,
                    properties: properties),
                rangeValue: resolvedRangeValue(
                    for: view,
                    properties: properties),
                textSelection: resolvedTextSelection(
                    for: view,
                    properties: properties),
                relationships: properties.relationships,
                frameInScene: sceneFrame(of: view, in: window),
                liveRegion: properties.liveRegion,
                itemCount: collection?.accessibilityItemCount)
            writes.append(
                Record(
                    node: node,
                    action: actions.isEmpty
                        ? nil : attachedAction(for: view, actionHandler(for: view))))
            if oldElement != element { branch.roots = [node.id] }
        } else {
            branch.roots = childRoots
        }
        return oldRoots != branch.roots
    }

    private func build(
        virtual: AccessibilityVirtualElement,
        owner: View,
        parentID: AccessibilityID?,
        window: Window,
        itemIndex: Int? = nil
    ) -> SubtreeResult {
        currentMetrics.nodesVisited &+= 1
        let frame = window.sceneRect(fromWindow: owner.convert(virtual.frame, to: nil))
        let hidden = excluded(frame)
        var childResults: [SubtreeResult] = []
        childResults.reserveCapacity(virtual.children.count)
        for child in virtual.children {
            childResults.append(
                build(
                    virtual: child,
                    owner: owner,
                    parentID: hidden ? parentID : virtual.id,
                    window: window))
        }
        var result = SubtreeResult.empty
        for child in childResults {
            result.nodes.merge(child.nodes) { _, latest in latest }
            currentMetrics.entriesMerged += UInt64(child.nodes.count + child.handlers.count)
            result.handlers.merge(child.handlers) { _, latest in latest }
        }
        let properties = virtual.properties
        let childIDs = childResults.flatMap(\.roots)
        if hidden {
            result.roots = childIDs
            return result
        }
        let node = AccessibilityNodeSnapshot(
            id: virtual.id,
            parentID: parentID,
            childIDs: childIDs,
            windowID: window.id,
            role: properties.role ?? .group,
            label: properties.label,
            description: properties.description ?? properties.hint,
            value: properties.traits.contains(.secureText)
                ? nil
                : properties.value,
            state: state(from: properties, actions: virtual.actions),
            actions: virtual.actions,
            orientation: properties.orientation,
            rangeValue: properties.rangeValue,
            textSelection: properties.traits.contains(.secureText)
                ? nil
                : properties.textSelection,
            relationships: properties.relationships,
            frameInScene: frame,
            liveRegion: properties.liveRegion,
            itemIndex: itemIndex)
        result.nodes[node.id] = node
        result.roots = [node.id]
        if let handler = virtual.actionHandler {
            result.handlers[node.id] = attachedAction(for: owner, handler)
        }
        return result
    }

    private func attachedAction(for view: View, _ action: @escaping ActionHandler) -> ActionHandler
    {
        let attachment = view.attachmentGeneration
        return { [weak view, weak scene] request in
            guard let scene, let view, view.attachmentGeneration == attachment,
                let window = view.window, window.windowScene === scene, window.isVisible
            else { return false }
            return action(request)
        }
    }

    private func excluded(_ frame: Rect) -> Bool {
        exclusions.contains {
            !frame.isEmpty && $0.x <= frame.x && $0.y <= frame.y
                && frame.x + frame.width <= $0.x + $0.width
                && frame.y + frame.height <= $0.y + $0.height
        }
    }

    private func sceneFrame(of view: View, in window: Window) -> Rect {
        window.sceneRect(fromWindow: view.convert(view.bounds, to: nil))
    }

    private func resolvedProperties(
        for view: View
    ) -> AccessibilityProperties {
        var properties = view.accessibilityProperties
        if let field = view as? any RetainedTextEditorAccessibility {
            properties.traits.insert(.editable)
            if field.accessibilityEditorIsSecure {
                properties.traits.insert(.secureText)
                properties.value = nil
                properties.textSelection = nil
            } else {
                properties.value = field.accessibilityEditorText
            }
            if field.accessibilityEditorIsMultiline {
                properties.traits.insert(.multiline)
                properties.role = .textArea
            }
        }
        if let toggle = view as? Toggle, toggle.isOn {
            properties.traits.insert(.checked)
        }
        return properties
    }

    private func resolvedLabel(
        for view: View,
        properties: AccessibilityProperties
    ) -> String? {
        if let label = properties.label { return label }
        if let button = view as? Button, !button.title.isEmpty {
            return button.title
        }
        if let label = view as? Label, !label.text.isEmpty {
            return label.text
        }
        return nil
    }

    private func secureValue(
        for view: View,
        properties: AccessibilityProperties
    ) -> String? {
        if properties.traits.contains(.secureText)
            || (view as? any RetainedTextEditorAccessibility)?
                .accessibilityEditorIsSecure == true
        {
            return nil
        }
        return properties.value
    }

    private func state(
        for view: View,
        properties: AccessibilityProperties
    ) -> AccessibilityState {
        var result = state(from: properties)
        result.insert(.visible)
        if view.acceptsFirstResponder { result.insert(.focusable) }
        if view.isFocused { result.insert(.focused) }
        if let control = view as? Control {
            if control.isEnabled { result.insert(.enabled) }
            if control.isSelected { result.insert(.selected) }
        } else if !properties.traits.contains(.disabled) {
            result.insert(.enabled)
        }
        return result
    }

    private func state(
        from properties: AccessibilityProperties,
        actions: Set<AccessibilityAction> = []
    ) -> AccessibilityState {
        var result: AccessibilityState = [.visible]
        if !properties.traits.contains(.disabled) {
            result.insert(.enabled)
        }
        if properties.traits.contains(.selected) {
            result.insert(.selected)
        }
        if properties.traits.contains(.checked) {
            result.insert(.checked)
        }
        if properties.traits.contains(.expanded) {
            result.insert(.expanded)
        }
        if properties.traits.contains(.editable) {
            result.insert(.editable)
        }
        if properties.traits.contains(.secureText) {
            result.insert(.secure)
        }
        if properties.traits.contains(.modal) {
            result.insert(.modal)
        }
        if properties.traits.contains(.multiline) {
            result.insert(.multiline)
        }
        if actions.contains(.focus) {
            result.insert(.focusable)
        }
        return result
    }

    private func actions(for view: View) -> Set<AccessibilityAction> {
        var result: Set<AccessibilityAction> = []
        if view.acceptsFirstResponder {
            result.insert(.focus)
        }
        if view is Control,
            !(view is any RetainedTextEditorAccessibility),
            !(view is Slider),
            !(view is RangeSlider)
        {
            result.insert(.press)
        }
        if view is Slider {
            result.formUnion([.increment, .decrement, .setValue])
        }
        if let field = view as? any RetainedTextEditorAccessibility,
            !field.accessibilityEditorIsSecure
        {
            result.formUnion([
                .setText, .setSelection, .copy, .cut, .paste,
                .selectAll, .undo, .redo,
            ])
        }
        return result
    }

    private func actionHandler(for view: View) -> ActionHandler {
        { [weak view] request in
            guard let view else { return false }
            if let custom = view.storedAccessibilityActions[request.action] {
                return custom(request)
            }
            switch request.action {
            case .focus:
                return view.window?.makeFirstResponder(view) == true
            case .press, .select:
                guard let control = view as? Control else { return false }
                return control.performPrimaryAction(
                    event: Event(type: .action)) != .notHandled
            case .increment, .decrement:
                let key: PhysicalKey =
                    request.action == .increment
                    ? .rightArrow
                    : .leftArrow
                return view.handleEvent(
                    Event(
                        type: .keyDown,
                        keyCode: key)) != .notHandled
            case .setValue:
                guard let slider = view as? Slider,
                    let value = request.value
                else { return false }
                slider.value = value
                return true
            case .setText:
                guard
                    let field =
                        view as? any RetainedTextEditorAccessibility,
                    !field.accessibilityEditorIsSecure,
                    let text = request.text
                else { return false }
                field.accessibilityEditorText = text
                return true
            case .setSelection:
                guard
                    let field =
                        view as? any RetainedTextEditorAccessibility,
                    !field.accessibilityEditorIsSecure,
                    let selection = request.selection
                else { return false }
                field.setAccessibilityEditorSelection(
                    selection.utf16Range)
                return true
            case .copy:
                return view.performAction(
                    .copy,
                    event: Event(type: .action))
            case .cut:
                return view.performAction(
                    .cut,
                    event: Event(type: .action))
            case .paste:
                return view.performAction(
                    .paste,
                    event: Event(type: .action))
            case .selectAll:
                return view.performAction(
                    .selectAll,
                    event: Event(type: .action))
            case .undo:
                return view.performAction(
                    .undo,
                    event: Event(type: .action))
            case .redo:
                return view.performAction(
                    .redo,
                    event: Event(type: .action))
            case .expand, .collapse, .dismiss,
                .startDrag, .performDrop, .cancelDrag:
                return false
            }
        }
    }

    private func resolvedRangeValue(
        for view: View,
        properties: AccessibilityProperties
    ) -> AccessibilityRangeValue? {
        if let range = properties.rangeValue { return range }
        if let slider = view as? Slider {
            return AccessibilityRangeValue(
                minimum: slider.minimumValue,
                maximum: slider.maximumValue,
                current: slider.value,
                increment: slider.step)
        }
        if let progress = view as? ProgressIndicator, !progress.isIndeterminate {
            return AccessibilityRangeValue(
                minimum: 0,
                maximum: 1,
                current: progress.progress)
        }
        return nil
    }

    private func resolvedTextSelection(
        for view: View,
        properties: AccessibilityProperties
    ) -> AccessibilityTextSelection? {
        if let field = view as? any RetainedTextEditorAccessibility,
            !field.accessibilityEditorIsSecure
        {
            return AccessibilityTextSelection(
                utf16Range: field.accessibilityEditorSelection)
        }
        return properties.textSelection
    }

    private func resolvedOrientation(
        for view: View,
        properties: AccessibilityProperties
    ) -> AccessibilityOrientation? {
        if let orientation = properties.orientation { return orientation }
        if let progress = view as? ProgressIndicator {
            return progress.orientation == .vertical
                ? .vertical
                : .horizontal
        }
        if view is Slider || view is RangeSlider {
            return .horizontal
        }
        return nil
    }

    private func windowAccessibilityRole(
        _ window: Window
    ) -> AccessibilityRole {
        if window.root?.accessibilityRole == .dialog { return .dialog }
        if window.root?.accessibilityRole == .alert { return .alert }
        if window.role == .popup || window.role == .overlay { return .popover }
        return .window
    }

    private func windowState(_ window: Window) -> AccessibilityState {
        var state: AccessibilityState = [.enabled, .visible]
        if window.isKeyWindow { state.insert(.active) }
        if window.focusScopeRecords.contains(where: {
            $0.root?.focusScopeBehavior == .modal
        }) {
            state.insert(.modal)
        }
        return state
    }

    private func appendDerivedNotifications(
        from old: AccessibilityNodeSnapshot,
        to next: AccessibilityNodeSnapshot,
        into notifications: inout [AccessibilityNotification]
    ) {
        if old.frameInScene != next.frameInScene {
            notifications.append(.init(kind: .bounds, target: next.id))
        }
        if old.value != next.value
            || old.rangeValue != next.rangeValue
        {
            notifications.append(.init(kind: .value, target: next.id))
        }
        let selectionMask: AccessibilityState = [.selected, .checked]
        if old.textSelection != next.textSelection
            || old.state.intersection(selectionMask)
                != next.state.intersection(selectionMask)
        {
            notifications.append(
                .init(
                    kind: .selection,
                    target: next.id))
        }
        if old.parentID != next.parentID
            || old.childIDs != next.childIDs
        {
            notifications.append(
                .init(
                    kind: .structure,
                    target: next.id))
        }
        if old.liveRegion != next.liveRegion,
            next.liveRegion != .off
        {
            notifications.append(
                .init(
                    kind: .liveRegion,
                    target: next.id,
                    announcement: next.value ?? next.label))
        }
    }

    private func deduplicated(
        _ notifications: [AccessibilityNotification]
    ) -> [AccessibilityNotification] {
        var seen: Set<NotificationKey> = []
        return notifications.filter {
            seen.insert(NotificationKey($0)).inserted
        }
    }

    private func publishMetrics(
        _ metrics: AccessibilityPublicationMetrics
    ) {
        #if canImport(Tracy)
        Trace.plot(
            "swift.bitmeadow.accessibility.nodes_visited",
            metrics.nodesVisited)
        Trace.plot(
            "swift.bitmeadow.accessibility.cached_subtrees_reused",
            metrics.cachedSubtreesReused)
        Trace.plot(
            "swift.bitmeadow.accessibility.nodes_inserted",
            metrics.nodesInserted)
        Trace.plot(
            "swift.bitmeadow.accessibility.nodes_updated",
            metrics.nodesUpdated)
        Trace.plot(
            "swift.bitmeadow.accessibility.nodes_removed",
            metrics.nodesRemoved)
        Trace.plot(
            "swift.bitmeadow.accessibility.events_emitted",
            metrics.eventsEmitted)
        #endif
    }

    private struct NotificationKey: Hashable {
        var kind: AccessibilityNotificationKind
        var target: AccessibilityID?
        var announcement: String?

        init(_ notification: AccessibilityNotification) {
            kind = notification.kind
            target = notification.target
            announcement = notification.announcement
        }
    }
}
