@MainActor
package final class WindowList {
    private var items: [Window] = []
    /// Identity index over `items`. The authoritative `id -> Window` map (the server
    /// delegates `window(id:)` here rather than keeping a parallel dictionary), which
    /// also makes the family-tree walks O(1) per hop instead of O(n).
    private var byID: [WindowID: Window] = [:]
    /// `surfaceObjectId -> Window` index for the hot per-commit / per-input-event
    /// surface→window resolution. Maintained on add/remove and, when a window's
    /// `surfaceObjectId` is (re)assigned after add, through `onSurfaceObjectIdChange`.
    private var bySurfaceObjectId: [UInt32: Window] = [:]
    private var focusedWindowID: WindowID?
    /// Records lifecycle/focus changes for the observation stream. Set by the
    /// owning `BitmeadowCompositorServer`; nil leaves the list silent.
    package var onChange: ((DesktopChange) -> Void)?
    /// Hears that windows already listed changed their order.
    package var onReorder: (() -> Void)?

    package init() {}

    package var windows: [Window] { items }
    package var windowCount: Int { items.count }
    package var focusedWindow: Window? { focusedWindowID.flatMap(window(id:)) }

    package func window(id: WindowID) -> Window? {
        byID[id]
    }

    /// Resolve the window backing a Wayland surface wire id (`Window.surfaceObjectId`).
    /// The router's input/session-lock crossings use this to answer "which window owns
    /// this surface" without holding a window pointer across the `@c` boundary.
    package func window(bySurfaceObjectId surfaceObjectId: UInt32) -> Window? {
        guard surfaceObjectId != 0 else { return nil }
        return bySurfaceObjectId[surfaceObjectId]
    }

    package func add(_ window: Window) {
        if byID[window.id] != nil { return }
        items.insert(window, at: insertionIndex(forLevel: window.level))
        byID[window.id] = window
        if window.surfaceObjectId != 0 { bySurfaceObjectId[window.surfaceObjectId] = window }
        // The callbacks are installed only while this list owns the window and
        // are cleared on every detach path and in deinit. They capture the list
        // weakly: released off the main actor, the list's isolated deinit runs
        // later as a queued job, and a window callback in between would read
        // an unowned reference to a list already destroyed.
        window.onSurfaceObjectIdChange = { [weak self] w, old in
            guard let self else { return }
            if old != 0, self.bySurfaceObjectId[old] === w { self.bySurfaceObjectId[old] = nil }
            if w.surfaceObjectId != 0 { self.bySurfaceObjectId[w.surfaceObjectId] = w }
        }
        // A level change after add must re-sort the window into its new band, or the
        // level-sorted `items` invariant breaks (e.g. an Xwayland _NET_WM_STATE_ABOVE
        // toggle that previously mutated `level` without restacking).
        window.onLevelChange = { [weak self] w in
            _ = self?.restackByLevel(id: w.id)
        }
        onChange?(.windowAdded(window.id))
    }

    @discardableResult
    package func remove(id: WindowID) -> Window? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = items.remove(at: index)
        byID[id] = nil
        if removed.surfaceObjectId != 0, bySurfaceObjectId[removed.surfaceObjectId] === removed {
            bySurfaceObjectId[removed.surfaceObjectId] = nil
        }
        removed.onSurfaceObjectIdChange = nil
        removed.onLevelChange = nil
        let clearedFocus = focusedWindowID == id
        if clearedFocus { focusedWindowID = nil }
        onChange?(.windowRemoved(id))
        if clearedFocus { onChange?(.focusChanged(nil)) }
        return removed
    }

    @discardableResult
    package func raise(id: WindowID) -> Bool {
        guard byID[id] != nil else { return false }
        let before = orderedIDs()
        defer { if orderedIDs() != before { onReorder?() } }
        // Raise the whole window family (the clicked window's root ancestor and
        // all of its descendants), not just the one window, so a parent and its
        // dialogs travel together and a child is never left below its parent.
        // Re-inserting root-first then descendants in their existing back-to-front
        // order puts every child above its parent and preserves intra-family order.
        let root = familyRoot(of: id)
        for member in familyMembers(rootID: root) {
            guard let index = items.firstIndex(where: { $0.id == member }) else { continue }
            let window = items.remove(at: index)
            items.insert(window, at: insertionIndex(forLevel: window.level))
        }
        return true
    }

    /// Walk `parentWindowID` up to the topmost ancestor still present in the
    /// list. A dangling parent (closed) or a cycle terminates the walk, so the
    /// window becomes its own root.
    private func familyRoot(of id: WindowID) -> WindowID {
        var current = id
        var guardCount = 0
        while guardCount < items.count {
            guard let window = window(id: current),
                let parent = window.parentWindowID,
                byID[parent] != nil
            else { return current }
            current = parent
            guardCount += 1
        }
        return current
    }

    /// `rootID` followed by every window whose family root is `rootID`, the
    /// descendants kept in current back-to-front order.
    private func familyMembers(rootID: WindowID) -> [WindowID] {
        var members: [WindowID] = [rootID]
        for window in items where window.id != rootID && familyRoot(of: window.id) == rootID {
            members.append(window.id)
        }
        return members
    }

    @discardableResult
    package func restackByLevel(id: WindowID) -> Bool {
        raise(id: id)
    }

    @discardableResult
    package func place(id: WindowID, below siblingID: WindowID) -> Bool {
        guard let windowIndex = items.firstIndex(where: { $0.id == id }),
            let siblingIndex = items.firstIndex(where: { $0.id == siblingID })
        else { return false }
        let window = items.remove(at: windowIndex)
        let adjustedSiblingIndex = windowIndex < siblingIndex ? siblingIndex - 1 : siblingIndex
        // Keep the window within its own level band: placing purely by sibling index
        // could drop it into a different band and corrupt the level-sorted invariant
        // that insertionIndex/raise rely on. Clamp the target to [bandStart, bandEnd].
        var bandStart = 0
        while bandStart < items.count && items[bandStart].level < window.level { bandStart += 1 }
        var bandEnd = bandStart
        while bandEnd < items.count && items[bandEnd].level == window.level { bandEnd += 1 }
        let target = min(max(adjustedSiblingIndex, bandStart), bandEnd)
        items.insert(window, at: target)
        if target != windowIndex { onReorder?() }
        return true
    }

    @discardableResult
    package func focus(id: WindowID) -> Bool {
        guard byID[id] != nil else { return false }
        guard focusedWindowID != id else { return true }
        focusedWindowID = id
        onChange?(.focusChanged(id))
        return true
    }

    /// No window holds focus: keyboard focus left every window.
    package func clearFocus() {
        guard focusedWindowID != nil else { return }
        focusedWindowID = nil
        onChange?(.focusChanged(nil))
    }

    package func orderedIDs() -> [WindowID] {
        items.map(\.id)
    }

    package func frontToBackOrderedIDs() -> [WindowID] {
        items.reversed().map(\.id)
    }

    /// Windows ordered front-most first (top of the z-order first). The inverse
    /// of the back-to-front `windows` accessor.
    package var windowsFrontToBack: [Window] { items.reversed() }

    /// Back-to-front z-order index of `id` (0 = farthest back), or nil if absent.
    /// The tiebreak coordinate the fullscreen-occlusion predicate compares.
    package func backToFrontIndex(of id: WindowID) -> Int? {
        items.firstIndex { $0.id == id }
    }

    package func reset() {
        for window in items {
            window.onSurfaceObjectIdChange = nil
            window.onLevelChange = nil
        }
        items.removeAll(keepingCapacity: true)
        byID.removeAll(keepingCapacity: true)
        bySurfaceObjectId.removeAll(keepingCapacity: true)
        focusedWindowID = nil
    }

    isolated deinit {
        for window in items {
            window.onSurfaceObjectIdChange = nil
            window.onLevelChange = nil
        }
    }

    private func insertionIndex(forLevel level: Int32) -> Int {
        var index = 0
        while index < items.count && items[index].level <= level {
            index += 1
        }
        return index
    }
}

package struct WindowTransition: Sendable, Equatable {
    package var id: UInt64 = 0
    package var outputID: DisplayID?
    package var participantCount: UInt32 = 0

    package var isActive: Bool { id != 0 }
}
