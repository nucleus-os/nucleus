import NucleusGeometry

/// Exit motion before a layout member detaches.
public struct ArrangedSubviewRemovalTransition: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case slideTrailingFade
    }

    public var kind: Kind
    public var timing: AnimationTiming

    public init(kind: Kind, timing: AnimationTiming) {
        self.kind = kind
        self.timing = timing
    }

    public static func slideTrailingFade(duration: Double = 0.24)
        -> ArrangedSubviewRemovalTransition
    {
        ArrangedSubviewRemovalTransition(
            kind: .slideTrailingFade,
            timing: AnimationTiming(duration: duration)
        )
    }
}

/// Motion applied to the remaining members after removal.
public struct ArrangedSubviewReflowTransition: Sendable, Equatable {
    public var timing: AnimationTiming

    public init(timing: AnimationTiming) {
        self.timing = timing
    }

    public static func animated(duration: Double = 0.22) -> ArrangedSubviewReflowTransition {
        ArrangedSubviewReflowTransition(
            timing: AnimationTiming(duration: duration)
        )
    }
}

extension View {
    /// Serializes exit and reflow. A detached or interrupted request completes once.
    @discardableResult
    public func removeArrangedSubview(
        _ view: View, transition: ArrangedSubviewRemovalTransition,
        reflow: ArrangedSubviewReflowTransition, didRemove: (() -> Void)? = nil,
        completion: ((AnimationOutcome) -> Void)? = nil
    ) -> Bool {
        guard view.parentView === self, view.childSlot == .arranged else { return false }
        if removalTransaction == nil { removalTransaction = LayoutRemovalTransaction(self) }
        return removalTransaction!.enqueue(view, transition, reflow, didRemove, completion)
    }

    /// Whether a member is currently leaving this layout.
    public func isArrangedSubviewExiting(_ view: View) -> Bool {
        removalTransaction?.exiting === view
    }

    /// Cancels pending exits and settles an interrupted reflow at the final layout.
    public func cancelLayoutTransitions() { removalTransaction?.cancel() }
}

@MainActor
final class LayoutRemovalTransaction {
    private struct Request: ~Sendable {
        let view: View
        let attachment: UInt64
        let exit: ArrangedSubviewRemovalTransition
        let reflow: ArrangedSubviewReflowTransition
        let didRemove: (() -> Void)?
        let completion: ((AnimationOutcome) -> Void)?
    }

    private weak var owner: View?
    private var queue: [Request] = []
    private var current: Request?
    private(set) weak var exiting: View?
    private var handle: AnimationHandle?
    private var generation = 0

    init(_ owner: View) { self.owner = owner }

    func enqueue(
        _ view: View, _ exit: ArrangedSubviewRemovalTransition,
        _ reflow: ArrangedSubviewReflowTransition, _ didRemove: (() -> Void)?,
        _ completion: ((AnimationOutcome) -> Void)?
    ) -> Bool {
        guard current?.view !== view, !queue.contains(where: { $0.view === view }) else {
            return false
        }
        queue.append(
            Request(
                view: view, attachment: view.attachmentGeneration,
                exit: exit, reflow: reflow, didRemove: didRemove, completion: completion))
        start()
        return true
    }

    func cancel() {
        let pending = queue
        queue = []
        handle?.cancel()
        for request in pending { request.completion?(.cancelled) }
    }

    private func start() {
        guard let owner, current == nil, !queue.isEmpty else { return }
        let request = queue.removeFirst()
        current = request
        let view = request.view
        guard view.parentView === owner, view.attachmentGeneration == request.attachment else {
            finish(.cancelled)
            return
        }
        exiting = view
        let initial = view.frame
        let opacity = view.alphaValue
        generation += 1
        let token = generation
        let animation = owner.uiContext.animateValue(
            owner: owner,
            property: AnimationPropertyKey(rawValue: "layout-exit"), from: 0, to: 1,
            options: ValueAnimationOptions(timing: request.exit.timing)
        ) { [weak owner, weak view] progress in
            guard let view, let owner, view.parentView === owner,
                view.attachmentGeneration == request.attachment
            else { return }
            view.frame = Rect(
                x: initial.origin.x + (initial.size.width + 16) * progress,
                y: initial.origin.y, width: initial.size.width, height: initial.size.height)
            view.alphaValue = opacity * (1 - progress)
        } completion: { [weak self] outcome in
            guard let self, self.generation == token else { return }
            self.handle = nil
            self.exiting = nil
            guard let owner = self.owner, view.parentView === owner,
                view.attachmentGeneration == request.attachment
            else {
                self.finish(.cancelled)
                return
            }
            view.alphaValue = opacity
            view.frame = initial
            guard outcome == .completed || outcome == .skippedReducedMotion else {
                self.finish(outcome)
                return
            }
            self.reflow(owner, request)
        }
        if generation == token { handle = animation }
    }

    private func reflow(_ owner: View, _ request: Request) {
        let before = Dictionary(
            uniqueKeysWithValues: owner.arrangedSubviews.map { ($0.id, $0.frame) })
        owner.removeArrangedSubview(request.view)
        request.didRemove?()
        owner.layoutIfNeeded()
        let after = Dictionary(
            uniqueKeysWithValues: owner.arrangedSubviews.map { ($0.id, $0.frame) })
        generation += 1
        let token = generation
        let animation = owner.uiContext.animateValue(
            owner: owner,
            property: AnimationPropertyKey(rawValue: "layout-reflow"), from: 0, to: 1,
            options: ValueAnimationOptions(timing: request.reflow.timing)
        ) { [weak owner] progress in
            guard let owner else { return }
            for child in owner.arrangedSubviews {
                guard let initial = before[child.id], let final = after[child.id] else { continue }
                child.setAnimatedLayoutFrame(
                    .interpolate(from: initial, to: final, progress: progress))
            }
        } completion: { [weak self] outcome in
            guard let self, self.generation == token else { return }
            for child in self.owner?.arrangedSubviews ?? [] {
                if let frame = after[child.id] { child.setAnimatedLayoutFrame(frame) }
            }
            self.finish(outcome)
        }
        if generation == token { handle = animation }
    }

    private func finish(_ outcome: AnimationOutcome) {
        generation += 1
        let completed = current
        handle = nil
        current = nil
        completed?.completion?(outcome)
        start()
    }
}

extension View {
    fileprivate func setAnimatedLayoutFrame(_ rect: Rect) {
        let previous = uiContext.arrangingViewID
        uiContext.arrangingViewID = id
        frame = rect
        uiContext.arrangingViewID = previous
    }
}

extension Rect {
    fileprivate static func interpolate(
        from: Rect,
        to: Rect,
        progress: Double
    ) -> Rect {
        Rect(
            x: from.origin.x + (to.origin.x - from.origin.x) * progress,
            y: from.origin.y + (to.origin.y - from.origin.y) * progress,
            width: from.size.width + (to.size.width - from.size.width) * progress,
            height: from.size.height + (to.size.height - from.size.height) * progress
        )
    }
}
