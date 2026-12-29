import Observation
import Synchronization

/// A property update can replace its dependencies before any of them
/// change. The private read lets retirement cancel that registration.
final class ViewObservation: Observable, Sendable {
    private let registrar = ObservationRegistrar()
    private let changed = Atomic<Bool>(false)
    private var retired: Bool { false }
    @MainActor private weak var owner: View?

    @MainActor
    init(owner: View) {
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

extension View {
    final var hasPropertyWork: Bool { propertiesNeedUpdate || subtreePropertiesNeedUpdate }

    final func markSubtreeNeedsProperties() {
        var ancestor: View? = self
        while let current = ancestor, !current.subtreePropertiesNeedUpdate {
            current.subtreePropertiesNeedUpdate = true
            ancestor = current.parentView
        }
    }

    /// Schedules a content update before the next layout pass. Repeated
    /// requests before the pass coalesce into one call to `updateProperties()`.
    public final func setNeedsUpdateProperties() {
        guard !propertiesNeedUpdate else { return }
        propertiesNeedUpdate = true
        parentView?.markSubtreeNeedsProperties()
        uiContext.requestFrame()
    }

    /// Applies pending property changes to this view immediately, including
    /// observed writes awaiting delivery. Leaves descendant updates scheduled.
    public final func updatePropertiesIfNeeded() {
        guard propertiesNeedUpdate || propertyObservation?.needsUpdate == true else { return }
        propertiesNeedUpdate = false
        guard type(of: self) != View.self else { return }
        let observation = ViewObservation(owner: self)
        propertyObservation = observation
        observation.update()
    }

    final func updateSubtreeProperties() {
        guard hasPropertyWork, !uiContext.deferringLayoutChanges else { return }
        var stack = [(self, attachmentGeneration)]
        while let (view, generation) = stack.popLast() {
            guard generation == view.attachmentGeneration else { continue }
            view.updatePropertiesIfNeeded()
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
