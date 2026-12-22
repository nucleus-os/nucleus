package import NucleusUI

enum AtSPIInterface {
    static let accessible = "org.a11y.atspi.Accessible"
    static let action = "org.a11y.atspi.Action"
    static let application = "org.a11y.atspi.Application"
    static let component = "org.a11y.atspi.Component"
    static let editableText = "org.a11y.atspi.EditableText"
    static let selection = "org.a11y.atspi.Selection"
    static let text = "org.a11y.atspi.Text"
    static let value = "org.a11y.atspi.Value"
}

struct AtSPIExportedObject: Sendable, Equatable {
    var id: AccessibilityID?
    var path: String
    var parentPath: String?
    var childPaths: [String]
    var role: UInt32
    var roleName: String
    var name: String
    var description: String
    var valueText: String
    var states: [UInt32]
    var interfaces: [String]
    var actions: [AccessibilityAction]
    var frame: Rect
    var range: AccessibilityRangeValue?
    var textSelection: AccessibilityTextSelection?
    var relationships: [UInt32: [String]]
    var isSecure: Bool
    /// Set for a virtualized collection, whose `childPaths` hold only the
    /// items its viewport shows.
    var itemCount: Int?
    var itemIndex: Int?

    var text: String {
        guard !isSecure else { return "" }
        return valueText.isEmpty ? name : valueText
    }

    var parameterlessActions: [AccessibilityAction] {
        actions.filter {
            $0 != .setValue && $0 != .setText && $0 != .setSelection
        }
    }
}

enum AtSPIEventKind: Sendable, Equatable {
    case windowCreated
    case windowDestroyed
    case focus
    case stateChanged
    case propertyChanged
    case textChanged
    case valueChanged
    case selectionChanged
    case childrenAdded
    case childrenRemoved
    case boundsChanged
    case announcement
    case liveRegion
}

struct AtSPIEvent: Sendable, Equatable {
    var kind: AtSPIEventKind
    var sourcePath: String
    var relatedPath: String?
    var detail: String
    var detail1: Int32
    var detail2: Int32
    var text: String?

    init(
        kind: AtSPIEventKind,
        sourcePath: String,
        relatedPath: String? = nil,
        detail: String = "",
        detail1: Int32 = 0,
        detail2: Int32 = 0,
        text: String? = nil
    ) {
        self.kind = kind
        self.sourcePath = sourcePath
        self.relatedPath = relatedPath
        self.detail = detail
        self.detail1 = detail1
        self.detail2 = detail2
        self.text = text
    }
}

struct AtSPIExportUpdate: Sendable, Equatable {
    var objects: [String: AtSPIExportedObject]
    var addedPaths: [String]
    var removedPaths: [String]
    var events: [AtSPIEvent]
}

package struct AtSPIProjectionResult: Sendable, Equatable {
    package var exportedObjects: UInt64
    package var addedPaths: UInt64
    package var removedPaths: UInt64
    package var emittedEvents: UInt64
    package var objectsProjected: UInt64
    package var objectsReused: UInt64
}

package struct AtSPIExportModel: Sendable {
    static let rootPath = "/org/a11y/atspi/accessible/root"
    static let nullPath = "/org/a11y/atspi/null"

    private(set) var objects: [String: AtSPIExportedObject] = [:]
    private(set) var idToPath: [AccessibilityID: String] = [:]
    private var rootIDs: [AccessibilityID] = []
    private var objectsProjected: UInt64 = 0
    private var objectsReused: UInt64 = 0
    let applicationName: String

    package init(applicationName: String) {
        self.applicationName = applicationName
    }

    package mutating func project(
        snapshot: AccessibilityTreeSnapshot,
        update: AccessibilityTreeUpdate
    ) -> AtSPIProjectionResult {
        let result = apply(snapshot: snapshot, update: update)
        return AtSPIProjectionResult(
            exportedObjects: UInt64(result.objects.count),
            addedPaths: UInt64(result.addedPaths.count),
            removedPaths: UInt64(result.removedPaths.count),
            emittedEvents: UInt64(result.events.count),
            objectsProjected: objectsProjected,
            objectsReused: objectsReused)
    }

    mutating func apply(
        snapshot: AccessibilityTreeSnapshot,
        update: AccessibilityTreeUpdate
    ) -> AtSPIExportUpdate {
        let wasEmpty = objects.isEmpty
        let oldRootIDs = rootIDs
        var added: [String] = []
        var removed: [String] = []
        var removedObjects: [String: AtSPIExportedObject] = [:]
        var changedObjects: [String: AtSPIExportedObject] = [:]

        if wasEmpty {
            idToPath.reserveCapacity(snapshot.nodes.count)
            objects.reserveCapacity(snapshot.nodes.count + 1)
            for id in snapshot.nodes.keys {
                idToPath[id] = Self.path(for: id)
            }
            objects[Self.rootPath] = applicationObject(
                children: snapshot.rootIDs.compactMap { idToPath[$0] })
            for (id, node) in snapshot.nodes {
                guard let path = idToPath[id] else { continue }
                objects[path] = object(
                    for: node,
                    path: path,
                    idToPath: idToPath)
            }
            added = objects.keys.sorted()
            objectsProjected = UInt64(objects.count)
            objectsReused = 0
        } else {
            for id in update.removed {
                guard let path = idToPath.removeValue(forKey: id) else {
                    continue
                }
                if let object = objects.removeValue(forKey: path) {
                    removedObjects[path] = object
                    removed.append(path)
                }
            }

            for node in update.inserted {
                idToPath[node.id] = Self.path(for: node.id)
            }

            let insertedIDs = Set(update.inserted.map(\.id))
            let changedIDs = insertedIDs.union(update.updated.map(\.id))
            var projectedCount = 0
            for id in changedIDs.sorted() {
                guard let node = snapshot.nodes[id],
                    let path = idToPath[id]
                else { continue }
                if let previous = objects[path] {
                    changedObjects[path] = previous
                } else {
                    added.append(path)
                }
                objects[path] = object(
                    for: node,
                    path: path,
                    idToPath: idToPath)
                projectedCount += 1
            }

            if snapshot.rootIDs != oldRootIDs {
                objects[Self.rootPath] = applicationObject(
                    children: snapshot.rootIDs.compactMap { idToPath[$0] })
                projectedCount += 1
            }
            objectsProjected = UInt64(projectedCount)
            objectsReused = UInt64(max(0, objects.count - projectedCount))
            added.sort()
            removed.sort()
        }

        rootIDs = snapshot.rootIDs
        var events: [AtSPIEvent] = []

        events.reserveCapacity(added.count + removed.count)
        // An item that scrolls in or out of a collection's viewport was and
        // remains its child. Only a change in the collection's size reports
        // the items that came or went.
        func isScrolledItem(_ object: AtSPIExportedObject) -> Bool {
            guard object.itemIndex != nil, let parent = object.parentPath,
                let count = objects[parent]?.itemCount
            else { return false }
            return changedObjects[parent].map { $0.itemCount == count } ?? true
        }
        for path in added where path != Self.rootPath {
            guard let object = objects[path], !isScrolledItem(object) else { continue }
            if Self.isWindowRole(object.role) {
                events.append(
                    .init(
                        kind: .windowCreated,
                        sourcePath: path))
            }
            events.append(
                .init(
                    kind: .childrenAdded,
                    sourcePath: object.parentPath ?? Self.rootPath,
                    relatedPath: path,
                    detail: "add"))
        }
        for path in removed where path != Self.rootPath {
            guard let object = removedObjects[path], !isScrolledItem(object) else { continue }
            events.append(
                .init(
                    kind: .childrenRemoved,
                    sourcePath: object.parentPath ?? Self.rootPath,
                    relatedPath: path,
                    detail: "remove"))
            if Self.isWindowRole(object.role) {
                events.append(
                    .init(
                        kind: .windowDestroyed,
                        sourcePath: path))
            }
        }
        for path in changedObjects.keys.sorted() {
            guard let old = changedObjects[path],
                let current = objects[path],
                old != current
            else { continue }
            if old.states != current.states {
                events.append(
                    .init(
                        kind: .stateChanged,
                        sourcePath: path,
                        detail: "accessible-state",
                        detail1: 1))
            }
            if old.name != current.name {
                events.append(
                    .init(
                        kind: .propertyChanged,
                        sourcePath: path,
                        detail: "accessible-name",
                        text: current.name))
            }
            if old.description != current.description {
                events.append(
                    .init(
                        kind: .propertyChanged,
                        sourcePath: path,
                        detail: "accessible-description",
                        text: current.description))
            }
            if current.interfaces.contains(AtSPIInterface.text),
                !current.isSecure,
                old.text != current.text
            {
                events.append(
                    .init(
                        kind: .textChanged,
                        sourcePath: path,
                        detail: "insert",
                        detail1: 0,
                        detail2: Int32(clamping: current.text.count),
                        text: current.text))
            }
        }
        for notification in update.notifications {
            let currentPath = notification.target.flatMap {
                idToPath[$0]
            }
            let oldPath = notification.target.flatMap {
                removedObjects[Self.path(for: $0)]?.path
            }
            guard let path = currentPath ?? oldPath else { continue }
            switch notification.kind {
            case .focus:
                events.append(
                    .init(
                        kind: .focus,
                        sourcePath: path,
                        detail1: 1))
            case .value:
                events.append(
                    .init(
                        kind: .valueChanged,
                        sourcePath: path,
                        detail: "accessible-value",
                        text: objects[path]?.valueText))
            case .selection:
                events.append(
                    .init(
                        kind: .selectionChanged,
                        sourcePath: path))
            case .structure:
                // Add/remove events above carry the concrete child reference.
                break
            case .bounds:
                events.append(
                    .init(
                        kind: .boundsChanged,
                        sourcePath: path))
            case .announcement:
                events.append(
                    .init(
                        kind: .announcement,
                        sourcePath: path,
                        text: notification.announcement))
            case .liveRegion:
                events.append(
                    .init(
                        kind: .liveRegion,
                        sourcePath: path,
                        text: notification.announcement))
            }
        }

        return AtSPIExportUpdate(
            objects: objects,
            addedPaths: added,
            removedPaths: removed,
            events: deduplicate(events))
    }

    func object(for id: AccessibilityID) -> AtSPIExportedObject? {
        idToPath[id].flatMap { objects[$0] }
    }

    private static let pathPrefix = "/org/a11y/atspi/accessible/"

    static func path(for id: AccessibilityID) -> String {
        pathPrefix + id.pathComponent
    }

    static func id(for path: String) -> AccessibilityID? {
        guard path.hasPrefix(pathPrefix) else { return nil }
        return AccessibilityID(pathComponent: path.dropFirst(pathPrefix.count))
    }

    /// Project a collection item the snapshot leaves out, without keeping it.
    func object(describing node: AccessibilityNodeSnapshot) -> AtSPIExportedObject {
        object(for: node, path: Self.path(for: node.id), idToPath: idToPath)
    }

    private func applicationObject(
        children: [String]
    ) -> AtSPIExportedObject {
        AtSPIExportedObject(
            id: nil,
            path: Self.rootPath,
            parentPath: nil,
            childPaths: children,
            role: 75,
            roleName: "application",
            name: applicationName,
            description: "",
            valueText: "",
            states: stateWords(
                for: .application, state: [.active, .enabled, .visible],
                orientation: nil, text: false, secure: false),
            interfaces: [
                AtSPIInterface.accessible,
                AtSPIInterface.application,
                AtSPIInterface.component,
            ],
            actions: [],
            frame: .zero,
            range: nil,
            textSelection: nil,
            relationships: [:],
            isSecure: false)
    }

    private func object(
        for node: AccessibilityNodeSnapshot,
        path: String,
        idToPath: [AccessibilityID: String]
    ) -> AtSPIExportedObject {
        let state = node.state
        let secure = state.contains(.secure)
        let text = isTextRole(node.role)
        let role = atspiRole(node.role, secure: secure)
        let actions = node.actions.sorted {
            actionOrder($0) < actionOrder($1)
        }
        var interfaces = [
            AtSPIInterface.accessible,
            AtSPIInterface.component,
        ]
        if actions.contains(where: {
            $0 != .setValue && $0 != .setText && $0 != .setSelection
        }) {
            interfaces.append(AtSPIInterface.action)
        }
        if node.rangeValue != nil {
            interfaces.append(AtSPIInterface.value)
        }
        if text && !secure {
            interfaces.append(AtSPIInterface.text)
            if state.contains(.editable) {
                interfaces.append(AtSPIInterface.editableText)
            }
        }
        if isSelectionContainer(node.role) {
            interfaces.append(AtSPIInterface.selection)
        }
        return AtSPIExportedObject(
            id: node.id,
            path: path,
            parentPath: node.parentID.flatMap { idToPath[$0] }
                ?? Self.rootPath,
            childPaths: node.childIDs.compactMap { idToPath[$0] },
            role: role,
            roleName: roleName(node.role, secure: secure),
            name: node.label ?? "",
            description: node.description ?? "",
            valueText: node.value ?? "",
            states: stateWords(
                for: node.role, state: state, orientation: node.orientation,
                text: text, secure: secure, managesDescendants: node.itemCount != nil),
            interfaces: interfaces,
            actions: actions,
            frame: node.frameInScene,
            range: node.rangeValue,
            textSelection: node.textSelection,
            relationships: Dictionary(
                uniqueKeysWithValues: node.relationships.map {
                    (
                        relationshipCode($0.key),
                        $0.value.compactMap { idToPath[$0] }
                    )
                }),
            isSecure: secure,
            itemCount: node.itemCount,
            itemIndex: node.itemIndex)
    }

    // Resolve the UI flags once, then project each node directly into the
    // two AT-SPI state words. Enabled and visible each imply two states.
    private static let stateMasks: [(input: UInt64, output: UInt64)] = [
        (AccessibilityState.active.rawValue, 1 << 1),
        (AccessibilityState.checked.rawValue, 1 << 4),
        (AccessibilityState.editable.rawValue, 1 << 7),
        (AccessibilityState.enabled.rawValue, (1 << 8) | (1 << 24)),
        (AccessibilityState.expanded.rawValue, 1 << 10),
        (AccessibilityState.focusable.rawValue, 1 << 11),
        (AccessibilityState.focused.rawValue, 1 << 12),
        (AccessibilityState.modal.rawValue, 1 << 16),
        (AccessibilityState.multiline.rawValue, 1 << 17),
        (AccessibilityState.selected.rawValue, 1 << 23),
        (AccessibilityState.visible.rawValue, (1 << 25) | (1 << 30)),
    ]

    private func stateWords(
        for role: AccessibilityRole,
        state: AccessibilityState,
        orientation: AccessibilityOrientation?,
        text: Bool,
        secure: Bool,
        managesDescendants: Bool = false
    ) -> [UInt32] {
        let input = state.rawValue
        var bits: UInt64 = 0
        for mask in Self.stateMasks where input & mask.input == mask.input {
            bits |= mask.output
        }
        if text {
            if !state.contains(.multiline) { bits |= 1 << 26 }
            if !secure { bits |= 1 << 38 }
        }
        if orientation == .horizontal { bits |= 1 << 14 }
        if orientation == .vertical { bits |= 1 << 29 }
        if isSelectableRole(role) { bits |= 1 << 22 }
        if managesDescendants { bits |= 1 << 31 }
        switch role {
        case .checkBox, .radioButton, .switchControl, .toggleButton:
            bits |= 1 << 41
        default:
            break
        }
        return [UInt32(truncatingIfNeeded: bits), UInt32(bits >> 32)]
    }

    private func atspiRole(
        _ role: AccessibilityRole,
        secure: Bool
    ) -> UInt32 {
        if secure { return 40 }
        return switch role {
        case .application: 75
        case .window: 69
        case .dialog: 16
        case .alert: 2
        case .group, .radioGroup: 98
        case .button: 43
        case .toggleButton: 62
        case .checkBox: 7
        case .radioButton: 44
        case .switchControl: 130
        case .slider, .rangeSlider: 51
        case .progressIndicator: 42
        case .separator: 50
        case .staticText: 116
        case .heading: 83
        case .textField: 79
        case .textArea: 61
        case .image: 27
        case .link: 88
        case .list: 31
        case .listItem: 32
        case .grid: 55
        case .gridCell: 56
        case .menu: 33
        case .menuItem: 35
        case .tabList: 38
        case .tab: 37
        case .comboBox: 11
        case .popover: 41
        }
    }

    private func roleName(
        _ role: AccessibilityRole,
        secure: Bool
    ) -> String {
        secure ? "password text" : role.rawValue
    }

    private func isTextRole(_ role: AccessibilityRole) -> Bool {
        switch role {
        case .textField, .textArea, .staticText, .heading: true
        default: false
        }
    }

    private func isSelectionContainer(_ role: AccessibilityRole) -> Bool {
        switch role {
        case .list, .grid, .menu, .tabList, .radioGroup: true
        default: false
        }
    }

    private func isSelectableRole(_ role: AccessibilityRole) -> Bool {
        switch role {
        case .listItem, .gridCell, .menuItem, .tab, .radioButton: true
        default: false
        }
    }

    private static func isWindowRole(_ role: UInt32) -> Bool {
        role == 2 || role == 16 || role == 41 || role == 69
    }

    private func actionOrder(_ action: AccessibilityAction) -> Int {
        switch action {
        case .press: 0
        case .select: 1
        case .focus: 2
        case .increment: 3
        case .decrement: 4
        case .setValue: 5
        case .expand: 6
        case .collapse: 7
        case .dismiss: 8
        case .setText: 9
        case .setSelection: 10
        case .copy: 11
        case .cut: 12
        case .paste: 13
        case .selectAll: 14
        case .undo: 15
        case .redo: 16
        case .startDrag: 17
        case .performDrop: 18
        case .cancelDrag: 19
        }
    }

    private func relationshipCode(
        _ relationship: AccessibilityRelationshipKind
    ) -> UInt32 {
        switch relationship {
        case .labelledBy: 2
        case .describedBy: 18
        case .controls: 3
        case .controlledBy: 4
        case .memberOf: 5
        case .flowsTo: 10
        }
    }

    private func deduplicate(_ events: [AtSPIEvent]) -> [AtSPIEvent] {
        var seen: Set<EventKey> = []
        return events.filter { seen.insert(EventKey($0)).inserted }
    }

    private struct EventKey: Hashable {
        var kind: String
        var source: String
        var related: String?
        var detail: String
        var detail1: Int32
        var detail2: Int32
        var text: String?

        init(_ event: AtSPIEvent) {
            kind = String(describing: event.kind)
            source = event.sourcePath
            related = event.relatedPath
            detail = event.detail
            detail1 = event.detail1
            detail2 = event.detail2
            text = event.text
        }
    }
}
