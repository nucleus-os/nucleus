import Observation
import Synchronization

/// A view that projects model values into retained state before layout.
/// Only conforming views participate in automatic observation.
@MainActor
public protocol ViewPropertyUpdating: View {
    /// Read observable model values here. A change to any of those values
    /// schedules another update. Apply them to controls or invalidate the
    /// layout and drawing that depend on changed values.
    func updateProperties()
}

/// A property update can replace its dependencies before any of them
/// change. The private read lets retirement cancel that registration.
final class ViewObservation: Observable, Sendable {
    private let registrar = ObservationRegistrar()
    private let changed = Atomic<Bool>(false)
    private var retired: Bool { false }
    @MainActor private weak var owner: (any ViewPropertyUpdating)?

    @MainActor
    init(owner: any ViewPropertyUpdating) {
        self.owner = owner
    }

    deinit {
        registrar.didSet(self, keyPath: \.retired)
    }

    var needsUpdate: Bool { changed.load(ordering: .relaxed) }

    @MainActor
    func update() {
        guard let view = owner else { return }
        withObservationTracking(options: .didSet) {
            registrar.access(self, keyPath: \.retired)
            view.uiContext.construct { view.updateProperties() }
        } onChange: { [weak self] _ in
            guard let self, !self.changed.exchange(true, ordering: .relaxed)
            else { return }
            // Never carry the writer's task-local UI context into the queue.
            // Replacement or detach revokes an already queued invalidation.
            Task.detached { @MainActor [weak self] in
                guard let self, let view = self.owner, view.propertyObservation === self
                else { return }
                view.setNeedsUpdateProperties()
            }
        }
    }
}

extension ViewPropertyUpdating {
    /// Schedules a content update before the next layout pass. Repeated
    /// requests before the pass coalesce into one call to `updateProperties()`.
    public func setNeedsUpdateProperties() {
        guard !propertiesNeedUpdate else { return }
        propertiesNeedUpdate = true
        parentView?.markSubtreeNeedsProperties()
        uiContext.requestFrame()
    }

    /// Applies pending property changes to this view immediately, including
    /// observed writes awaiting delivery. Leaves descendant updates scheduled.
    public func updatePropertiesIfNeeded() {
        guard takePropertyUpdate() else { return }
        observeProperties()
    }

    fileprivate func observeProperties() {
        let observation = ViewObservation(owner: self)
        propertyObservation = observation
        observation.update()
    }
}

extension View {
    final var hasPropertyWork: Bool { propertiesNeedUpdate || subtreePropertiesNeedUpdate }

    final func markSubtreeNeedsProperties() {
        var ancestor: View? = self
        while let current = ancestor, !current.subtreePropertiesNeedUpdate {
            current.subtreePropertiesNeedUpdate = true
            ancestor = current.parentView
        }
    }

    fileprivate final func takePropertyUpdate() -> Bool {
        guard propertiesNeedUpdate || propertyObservation?.needsUpdate == true else { return false }
        propertiesNeedUpdate = false
        return true
    }

    final func updateSubtreeProperties() {
        guard hasPropertyWork, !uiContext.deferringLayoutChanges else { return }
        var stack = [(self, attachmentGeneration)]
        while let (view, generation) = stack.popLast() {
            guard generation == view.attachmentGeneration else { continue }
            // Discover participation on the first pass. Construction and
            // ancestors traversed for a dirty child need no type check.
            if view.takePropertyUpdate() {
                (view as? any ViewPropertyUpdating)?.observeProperties()
            }
            guard generation == view.attachmentGeneration, view.subtreePropertiesNeedUpdate else {
                continue
            }
            view.subtreePropertiesNeedUpdate = false
            for child in view.childViews.reversed() where child.hasPropertyWork {
                stack.append((child, child.attachmentGeneration))
            }
        }
    }

    final func resetPropertyObservation() {
        guard propertyObservation != nil else { return }
        propertyObservation = nil
        propertiesNeedUpdate = true
        parentView?.markSubtreeNeedsProperties()
    }
}
