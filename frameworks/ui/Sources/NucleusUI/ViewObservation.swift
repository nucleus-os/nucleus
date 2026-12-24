import Observation
import Synchronization

/// A one-shot registration for one pass. A pass can run again before any
/// dependency changes (for example on resize). Include a private read so
/// retiring the pass removes its registrations even from untouched models.
final class ViewObservation: Observable, Sendable {
    private let registrar = ObservationRegistrar()
    private let changed = Atomic<Bool>(false)
    private var retired: Bool { false }
    @MainActor var suspended = false

    deinit {
        registrar.didSet(self, keyPath: \.retired)
    }

    var needsUpdate: Bool { changed.load(ordering: .relaxed) }

    @MainActor
    func track(
        _ body: () -> Void,
        invalidate: @escaping @MainActor @Sendable (ViewObservation) -> Void
    ) {
        withObservationTracking(options: .didSet) {
            registrar.access(self, keyPath: \.retired)
            body()
        } onChange: { [weak self] _ in
            guard let self, !self.changed.exchange(true, ordering: .relaxed)
            else { return }
            // A writer can be off actor. Replacement or detach also revokes
            // an invalidation already waiting for its turn on the main actor.
            Task { @MainActor [weak self] in
                if let self, !self.suspended { invalidate(self) }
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
        if let pass = layoutObservation, pass.suspended {
            pass.suspended = false
            if pass.needsUpdate { setNeedsLayout() }
        }
        if let pass = displayObservation, pass.suspended {
            pass.suspended = false
            if pass.needsUpdate { setNeedsDisplay() }
        }
        let observation = ViewObservation()
        propertyObservation = observation
        observation.track {
            uiContext.construct { updateProperties() }
        } invalidate: { [weak self] pass in
            guard self?.propertyObservation === pass else { return }
            self?.setNeedsUpdateProperties()
        }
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

    final func trackLayout() {
        guard type(of: self) != View.self else { return }
        let observation = ViewObservation()
        layoutObservation = observation
        observation.track {
            layout()
        } invalidate: { [weak self] pass in
            guard self?.layoutObservation === pass else { return }
            self?.setNeedsLayout()
        }
    }

    final func trackDisplay(in context: GraphicsContext) {
        guard type(of: self) != View.self else { return draw(in: context) }
        let observation = ViewObservation()
        displayObservation = observation
        observation.track {
            draw(in: context)
        } invalidate: { [weak self] pass in
            guard self?.displayObservation === pass else { return }
            self?.setNeedsDisplay()
        }
    }

    final func resetViewObservations() {
        guard propertyObservation != nil || layoutObservation != nil || displayObservation != nil
        else { return }
        propertyObservation = nil
        propertiesNeedUpdate = true
        parentView?.markSubtreeNeedsProperties()
        // Preserve the dependency sets of retained geometry and paint.
        // A detached write only marks its pass stale. Unchanged views can
        // return without requesting a layout or another GPU image.
        layoutObservation?.suspended = true
        displayObservation?.suspended = true
    }
}
