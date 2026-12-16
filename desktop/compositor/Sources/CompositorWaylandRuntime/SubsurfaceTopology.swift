enum SubsurfaceStackEntry {
    case selfContent
    case child(WeakReference<WlSurface>)
}

/// Pending/current topology and synchronized-commit state for one wl_surface.
/// The aggregate owns this mechanism; all wire requests mutate it through the
/// methods on `WlSurface` below.
@MainActor
final class SubsurfaceTopology {
    weak var parent: WlSurface?
    private(set) var x: Int32 = 0
    private(set) var y: Int32 = 0
    private var pendingPosition: (x: Int32, y: Int32)?
    var synchronized = false
    var cachedCommit: SurfaceTransaction?
    /// The stacking applied, which the scene shows.
    private var stack: [SubsurfaceStackEntry] = []
    /// The stacking the latest commit set, applied or waiting in the queue:
    /// the base new requests edit.
    private var committedStack: [SubsurfaceStackEntry] = []
    private var pendingStack: [SubsurfaceStackEntry]?

    var children: [WlSurface] { Self.children(of: stack) }

    /// The children the latest commit set.
    var committedChildren: [WlSurface] { Self.children(of: committedStack) }

    private static func children(of stack: [SubsurfaceStackEntry]) -> [WlSurface] {
        stack.compactMap {
            if case .child(let child) = $0 {
                return child.value
            }
            return nil
        }
    }

    func order(parentID: UInt32) -> [UInt32] {
        stack.compactMap {
            switch $0 {
            case .selfContent:
                return parentID
            case .child(let child):
                return child.value?.objectId
            }
        }
    }

    func attach(owner: WlSurface, to parent: WlSurface) {
        self.parent = parent
        synchronized = true
        parent.subsurfaceTopology.addPendingChildOnTop(owner)
    }

    func detach(owner: WlSurface) {
        parent?.subsurfaceTopology.removeChild(owner)
        parent = nil
        pendingPosition = nil
    }

    func detachChildren(owner: WlSurface) {
        var detached: [WlSurface] = []
        for child in children + committedChildren + Self.children(of: pendingStack ?? [])
        where !detached.contains(where: { $0 === child }) {
            detached.append(child)
        }
        stack.removeAll(keepingCapacity: false)
        committedStack.removeAll(keepingCapacity: false)
        pendingStack = nil
        for child in detached
        where child.subsurfaceTopology.parent === owner {
            child.subsurfaceTopology.parent = nil
            child.subsurfaceTopology.pendingPosition = nil
        }
    }

    func addPendingChildOnTop(_ child: WlSurface) {
        var next = pendingStack ?? committedStack
        if next.isEmpty {
            next = [.selfContent]
        }
        next.append(.child(WeakReference(child)))
        pendingStack = next
    }

    func removeChild(_ child: WlSurface) {
        func removing(_ entry: SubsurfaceStackEntry) -> Bool {
            if case .child(let candidate) = entry {
                return candidate.value == nil
                    || candidate.value === child
            }
            return false
        }
        stack.removeAll(where: removing)
        committedStack.removeAll(where: removing)
        pendingStack?.removeAll(where: removing)
    }

    func stagePosition(x: Int32, y: Int32) {
        pendingPosition = (x, y)
    }

    /// Takes the stacking and the children's positions pending for `owner`
    /// into the update its commit makes.
    func captureCommit() -> SubsurfaceTopologyUpdate {
        let stackUpdate = pendingStack
        if let pendingStack {
            committedStack = pendingStack
            self.pendingStack = nil
        }
        var positions: [SubsurfaceTopologyUpdate.Position] = []
        for child in committedChildren {
            guard let position = child.subsurfaceTopology.pendingPosition else { continue }
            child.subsurfaceTopology.pendingPosition = nil
            positions.append(.init(child: WeakReference(child), x: position.x, y: position.y))
        }
        return SubsurfaceTopologyUpdate(stack: stackUpdate, positions: positions)
    }

    /// Applies an update `owner` committed. A child destroyed or detached
    /// since then is left out.
    func apply(_ update: SubsurfaceTopologyUpdate, owner: WlSurface) {
        if let next = update.stack {
            stack = next.filter { entry in
                guard case .child(let child) = entry else { return true }
                return child.value?.subsurfaceTopology.parent === owner
            }
        }
        for position in update.positions {
            guard let child = position.child.value,
                child.subsurfaceTopology.parent === owner
            else { continue }
            child.subsurfaceTopology.x = position.x
            child.subsurfaceTopology.y = position.y
        }
    }

    @discardableResult
    func place(
        owner: WlSurface,
        child: WlSurface,
        relativeTo sibling: WlSurface,
        direction: WlSurface.PlaceDir
    ) -> Bool {
        guard child !== sibling else { return false }
        var next = pendingStack ?? committedStack
        guard let from = childIndex(child, in: next) else {
            return false
        }
        let entry = next.remove(at: from)
        let target =
            sibling === owner
            ? selfContentIndex(in: next)
            : childIndex(sibling, in: next)
        guard let target else { return false }
        let insertion = direction == .above ? target + 1 : target
        next.insert(entry, at: min(max(insertion, 0), next.count))
        pendingStack = next
        return true
    }

    private func childIndex(
        _ child: WlSurface,
        in stack: [SubsurfaceStackEntry]
    ) -> Int? {
        stack.firstIndex {
            if case .child(let candidate) = $0 {
                return candidate.value === child
            }
            return false
        }
    }

    private func selfContentIndex(
        in stack: [SubsurfaceStackEntry]
    ) -> Int? {
        stack.firstIndex {
            if case .selfContent = $0 { return true }
            return false
        }
    }
}

extension WlSurface {
    var subsurfaceParent: WlSurface? {
        subsurfaceTopology.parent
    }

    var subsurfaceX: Int32 {
        subsurfaceTopology.x
    }

    var subsurfaceY: Int32 {
        subsurfaceTopology.y
    }

    var isEffectivelySync: Bool {
        guard let parent = subsurfaceParent else { return false }
        return subsurfaceTopology.synchronized
            || parent.isEffectivelySync
    }

    var subsurfaceChildren: [WlSurface] {
        subsurfaceTopology.children
    }

    var subsurfaceOrder: [UInt32] {
        subsurfaceTopology.order(parentID: objectId)
    }

    func attachAsSubsurface(to parent: WlSurface) {
        subsurfaceTopology.attach(owner: self, to: parent)
    }

    func detachFromParent() {
        subsurfaceTopology.detach(owner: self)
    }

    func detachSubsurfaceChildren() {
        subsurfaceTopology.detachChildren(owner: self)
    }

    func setSubsurfacePosition(x: Int32, y: Int32) {
        subsurfaceTopology.stagePosition(x: x, y: y)
    }

    func setSubsurfaceSync(_ sync: Bool) {
        let wasSync = isEffectivelySync
        subsurfaceTopology.synchronized = sync
        if wasSync,
            !isEffectivelySync,
            let cached = subsurfaceTopology.cachedCommit
        {
            subsurfaceTopology.cachedCommit = nil
            applyCachedSubsurfaceCommit(cached)
        }
    }

    enum PlaceDir {
        case above
        case below
    }

    @discardableResult
    func placeChild(
        _ child: WlSurface,
        relativeTo sibling: WlSurface,
        _ direction: PlaceDir
    ) -> Bool {
        subsurfaceTopology.place(
            owner: self,
            child: child,
            relativeTo: sibling,
            direction: direction)
    }

    func wouldCreateSubsurfaceCycle(parent: WlSurface) -> Bool {
        if parent === self { return true }
        var ancestor: WlSurface? = parent
        while let current = ancestor {
            if current === self { return true }
            ancestor = current.subsurfaceParent
        }
        return false
    }
}

/// The stacking and child positions one content update of a parent sets.
struct SubsurfaceTopologyUpdate {
    struct Position {
        let child: WeakReference<WlSurface>
        let x: Int32
        let y: Int32
    }

    fileprivate(set) var stack: [SubsurfaceStackEntry]?
    fileprivate(set) var positions: [Position]

    /// Folds a later synchronized update over this one.
    func merging(_ later: SubsurfaceTopologyUpdate) -> SubsurfaceTopologyUpdate {
        SubsurfaceTopologyUpdate(
            stack: later.stack ?? stack, positions: positions + later.positions)
    }
}
