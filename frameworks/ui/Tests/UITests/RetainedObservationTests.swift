import UITestSupport
import Observation
import Testing

@testable import Layers
@testable import BitmeadowUI

@MainActor
@Observable
private final class RetainedObservationModel {
    var usesPrimary = true
    var primary = 0
    var secondary = 0
    var alpha = 1.0
    var accent = 0
}

@MainActor
private final class ObservedView: View, ViewPropertyUpdating {
    let model = RetainedObservationModel()
    var values: [Int] = []
    var layouts = 0
    var paints = 0
    var fraction = 1.0
    var accent = 0
    var placedFraction = 0.0
    var paintedAccent = 0
    var onUpdate: (() -> Void)?

    func updateProperties() {
        values.append(model.usesPrimary ? model.primary : model.secondary)
        if fraction != model.alpha {
            fraction = model.alpha
            setNeedsLayout()
        }
        if accent != model.accent {
            accent = model.accent
            setNeedsDisplay()
        }
        onUpdate?()
    }

    override func layout() {
        placedFraction = fraction
        layouts += 1
    }

    override func draw(in context: GraphicsContext) {
        paintedAccent = accent
        paints += 1
    }
}

/// A deadline that only the main actor's own turns consume.
///
/// The tests of one process share the main actor, and a synchronous test
/// holds it for as long as it runs: a stress test takes ten seconds and more
/// on a loaded runner. A wall-clock deadline expires inside that hold, and a
/// wait that reads it gives up in its first turn afterwards, while the update
/// it waits for is still queued behind it. This deadline charges each turn at
/// most `quantum`, so a hold costs one quantum and the wait keeps its turns.
@MainActor
private struct MainActorDeadline {
    static let quantum: Duration = .milliseconds(10)

    private var remaining: Duration
    private var lastTurn = ContinuousClock().now

    init(after timeout: Duration) {
        remaining = timeout
    }

    /// Charges the time since the previous turn and reports whether the
    /// deadline still lies ahead.
    mutating func hasTimeLeft() -> Bool {
        let now = ContinuousClock().now
        remaining -= min(lastTurn.duration(to: now), Self.quantum)
        lastTurn = now
        return remaining > .zero
    }
}

@MainActor
private final class ObservationUpdateLatch {
    private(set) var firstUpdates = 0
    private(set) var secondUpdates = 0
    private var expectedUpdates: (first: Int, second: Int)?
    private var continuation: CheckedContinuation<Void, Never>?

    func recordFirstUpdate() {
        firstUpdates += 1
        resumeIfExpected()
    }

    func recordSecondUpdate() {
        secondUpdates += 1
        resumeIfExpected()
    }

    func wait(
        forFirst first: Int,
        second: Int = 0,
        within timeout: Duration = .seconds(5),
        performing mutation: @MainActor () -> Void
    ) async {
        precondition(continuation == nil)
        expectedUpdates = (first, second)
        let expiry = Task { @MainActor in
            var deadline = MainActorDeadline(after: timeout)
            while deadline.hasTimeLeft() {
                do { try await Task.sleep(for: MainActorDeadline.quantum) } catch { return }
            }
            guard !Task.isCancelled, let continuation else { return }
            Issue.record(
                "Expected updates (\(first), \(second)), got (\(firstUpdates), \(secondUpdates))")
            self.expectedUpdates = nil
            self.continuation = nil
            continuation.resume()
        }
        defer { expiry.cancel() }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            mutation()
            resumeIfExpected()
        }
    }

    private func resumeIfExpected() {
        guard let expectedUpdates,
            firstUpdates == expectedUpdates.first,
            secondUpdates == expectedUpdates.second,
            let continuation
        else { return }
        self.expectedUpdates = nil
        self.continuation = nil
        continuation.resume()
    }
}

@MainActor
@Suite(.uiContext, .serialized)
/// Release lifecycle gate. Live-token and exactly-once teardown counts are
/// structural invariants, not wall-clock thresholds.
struct BitmeadowFoundationLifecycleStressTests {
    /// Waits until an observation has produced the effect a check is about to
    /// assert.
    ///
    /// The hops between a write and its observed update are not a constant a
    /// test can count: the Sendable callback re-enters the main actor and the
    /// token yields once more to coalesce a turn's writes, and how many turns
    /// that takes depends on what else the cooperative pool is running.
    /// Waiting on the effect returns as soon as it lands and bounds the wait
    /// rather than reading a half-drained boundary. The bound counts the
    /// main actor's turns, so another test holding the actor does not spend
    /// it.
    private func settleObservationBoundary(
        until isSettled: @MainActor () -> Bool,
        within timeout: Duration = .seconds(5)
    ) async {
        var deadline = MainActorDeadline(after: timeout)
        while !isSettled() {
            guard deadline.hasTimeLeft() else { return }
            await Task.yield()
        }
    }

    /// Yields enough turns for a pending update to arrive, for a check that
    /// asserts none is coming.
    ///
    /// A check like that cannot be waited into correctness: an update that has
    /// not happened yet and one that will never happen look the same, so this
    /// bounds the window instead of proving a negative. It is also why such a
    /// check never fails early, and why only the waits above could flake.
    private func drainPendingObservationUpdates() async {
        for _ in 0..<4 {
            await Task.yield()
        }
    }

    @Test
    func propertyUpdatesInvalidateOnlyChangedOutputs() async {
        let root = View()
        let view = ObservedView()
        root.addSubview(view)
        view.frame = Rect(x: 0, y: 0, width: 64, height: 64)
        LayoutScheduler.run(roots: [root])
        #expect(view.values == [0])
        #expect(view.layouts == 1 && view.paints == 1)
        view.model.primary = 1
        view.model.primary = 2
        await settleObservationBoundary { root.hasPropertyWork }
        LayoutScheduler.run(roots: [root])
        #expect(view.values == [0, 2])
        #expect(view.layouts == 1 && view.paints == 1)
        view.model.alpha = 0.5
        await settleObservationBoundary { root.hasPropertyWork }
        LayoutScheduler.run(roots: [root])
        #expect(view.layouts == 2 && view.paints == 1)
        #expect(view.placedFraction == 0.5)
        view.model.accent = 3
        await settleObservationBoundary { root.hasPropertyWork }
        LayoutScheduler.run(roots: [root])
        #expect(view.layouts == 2 && view.paints == 2)
        #expect(view.paintedAccent == 3)
        #expect(view.values == [0, 2, 2, 2])
        view.model.secondary = 3
        view.model.usesPrimary = false
        view.updatePropertiesIfNeeded()
        view.model.primary = 4
        await drainPendingObservationUpdates()
        LayoutScheduler.run(roots: [root])
        #expect(view.values == [0, 2, 2, 2, 3])
        view.model.secondary = 5
        await settleObservationBoundary { root.hasPropertyWork }
        LayoutScheduler.run(roots: [root])
        #expect(view.values == [0, 2, 2, 2, 3, 5])
        #expect(view.layouts == 2 && view.paints == 2)
    }

    @Test
    func onlyModelOwnersRegisterInANestedControlTree() {
        final class Container: View {}
        let root = Container()
        let button = Button(title: "Save")
        let owner = ObservedView()
        root.addSubview(button)
        button.addSubview(owner)
        LayoutScheduler.run(roots: [root])
        #expect(root.propertyObservation == nil && button.propertyObservation == nil)
        #expect(!root.hasPropertyWork && !button.hasPropertyWork)
        #expect(owner.values == [0])

        button.removeFromSuperview()
        owner.model.primary = 7
        root.addSubview(button)
        LayoutScheduler.run(roots: [root])
        #expect(root.propertyObservation == nil && button.propertyObservation == nil)
        #expect(owner.values == [0, 7])
        #expect(!root.hasPropertyWork)
    }

    @Test
    func layoutAndDrawingDoNotSubscribeToModelReads() async {
        final class Probe: View {
            let model = RetainedObservationModel()
            var placed = 0
            var painted = 0
            override func layout() { placed = model.primary }
            override func draw(in context: GraphicsContext) { painted = model.secondary }
        }
        let view = Probe()
        view.frame = Rect(width: 64, height: 64)
        LayoutScheduler.run(roots: [view])
        view.model.primary = 1
        view.model.secondary = 2
        await drainPendingObservationUpdates()
        #expect(!LayoutScheduler.hasPendingWork(roots: [view]))
        LayoutScheduler.run(roots: [view])
        #expect(view.placed == 0 && view.painted == 0)
        view.setNeedsLayout()
        view.setNeedsDisplay()
        LayoutScheduler.run(roots: [view])
        #expect(view.placed == 1 && view.painted == 2)
    }

    @Test
    func pendingPropertyInvalidationDoesNotKeepTheConstructionScopeAlive() {
        weak var owner: UIContext?
        weak var child: ObservedView?
        func writeAndRelease() {
            let context = UIContext(services: .inMemory(), runtimeHost: .inMemory())
            owner = context
            context.construct {
                let view = ObservedView()
                child = view
                view.updatePropertiesIfNeeded()
                view.model.primary = 1
            }
        }
        writeAndRelease()
        #expect(child == nil)
        #expect(owner == nil)
    }

    @Test
    func automaticUpdatesCancelOnRemovalAndResumeOnReattachment() async {
        let root = View()
        let container = View()
        let view = ObservedView()
        root.addSubview(container)
        container.addSubview(view)
        LayoutScheduler.run(roots: [root])
        weak let old = view.propertyObservation
        view.model.primary = 1
        container.removeFromSuperview()
        #expect(old == nil)
        view.model.primary = 2
        await drainPendingObservationUpdates()
        LayoutScheduler.run(roots: [root])
        #expect(view.values == [0])
        root.addSubview(container)
        LayoutScheduler.run(roots: [root])
        #expect(view.values == [0, 2])
        view.setNeedsUpdateProperties()
        view.setNeedsUpdateProperties()
        LayoutScheduler.run(roots: [root])
        #expect(view.values == [0, 2, 2])
        view.model.primary = 3
        await settleObservationBoundary { root.hasPropertyWork }
        LayoutScheduler.run(roots: [root])
        #expect(view.values == [0, 2, 2, 3])
    }

    @Test
    func onlyChangedPassesRunWhenAViewReturns() async {
        let root = View()
        let view = ObservedView()
        view.frame = Rect(x: 0, y: 0, width: 64, height: 64)
        root.addSubview(view)
        LayoutScheduler.run(roots: [root])
        view.removeFromSuperview()
        root.addSubview(view)
        LayoutScheduler.run(roots: [root])
        #expect(view.layouts == 1 && view.paints == 1)
        view.model.alpha = 0.5
        view.removeFromSuperview()
        view.model.accent = 2
        await drainPendingObservationUpdates()
        #expect(!view.needsLayout && !view.needsDisplay)
        root.addSubview(view)
        LayoutScheduler.run(roots: [root])
        #expect(view.layouts == 2 && view.paints == 2)
        #expect(view.placedFraction == 0.5 && view.paintedAccent == 2)
        view.model.accent = 3
        await settleObservationBoundary { root.hasPropertyWork }
        LayoutScheduler.run(roots: [root])
        #expect(view.layouts == 2 && view.paints == 3)
    }

    @Test
    func propertyUpdateCanRemoveAPendingSibling() {
        let root = View()
        let first = ObservedView()
        let second = ObservedView()
        root.addSubview(first)
        root.addSubview(second)
        first.onUpdate = { second.removeFromSuperview() }
        LayoutScheduler.run(roots: [root])
        #expect(first.values == [0])
        #expect(second.values.isEmpty)
    }

    @Test
    func writesCoalesceAndPublishOneRetainedMutation() async throws {
        let sink = InMemoryCommitSink()
        let visualContext = try Context(
            contextID: 9_001,
            commitSink: sink)
        let publisher = ViewLayerPublisher(context: visualContext)
        let model = RetainedObservationModel()
        let view = View()
        var updates = 0

        _ = view.observe(model) { view, model in
            updates += 1
            view.frame = Rect(
                x: Double(model.primary),
                y: 0,
                width: 10,
                height: 10)
        }
        _ = try publisher.publish(roots: [view])
        let baselineTransactionCount = sink.transactions.count

        model.primary = 1
        model.primary = 2
        model.primary = 3
        await settleObservationBoundary(until: { updates == 2 })

        #expect(updates == 2)
        #expect(view.frame.origin.x == 3)
        _ = try publisher.publish(roots: [view])
        #expect(sink.transactions.count == baselineTransactionCount + 1)
        #expect(sink.transactions.last?.propertyUpdates.count == 1)
    }

    @Test
    func dependencyTrackingDropsValuesNoLongerRead() async {
        let model = RetainedObservationModel()
        let view = View()
        var updates = 0

        _ = view.observe(model) { view, model in
            updates += 1
            view.alphaValue =
                Double(
                    model.usesPrimary ? model.primary : model.secondary
                ) / 100
        }
        #expect(updates == 1)

        model.usesPrimary = false
        await settleObservationBoundary(until: { updates == 2 })
        #expect(updates == 2)

        // Primary is no longer read, so no update is coming and none can be
        // waited for.
        model.primary = 90
        await drainPendingObservationUpdates()
        #expect(updates == 2)

        model.secondary = 40
        await settleObservationBoundary(until: { updates == 3 })
        #expect(updates == 3)
        #expect(view.alphaValue == 0.4)
    }

    @Test
    func hierarchyRemovalCancelsQueuedUpdateAndReleasesCaptures()
        async
    {
        let baseline = RetainedObservationToken.liveCount
        let parent = View()
        var child: View? = View()
        var model: RetainedObservationModel? = RetainedObservationModel()
        weak let weakModel = model
        weak let weakChild = child
        var updates = 0

        parent.addSubview(child!)
        var token: RetainedObservationToken? = child!.observe(
            model!,
            capturePolicy: .strong
        ) { view, model in
            updates += 1
            view.isHidden = model.primary != 0
        }
        #expect(RetainedObservationToken.liveCount == baseline + 1)

        model!.primary = 1
        child!.removeFromSuperview()
        #expect(token?.isCancelled == true)
        // The token is cancelled, so the queued update must not arrive.
        await drainPendingObservationUpdates()
        #expect(updates == 1)

        model = nil
        child = nil
        token = nil
        await settleObservationBoundary(until: {
            weakModel == nil && weakChild == nil
                && RetainedObservationToken.liveCount == baseline
        })
        #expect(weakModel == nil)
        #expect(weakChild == nil)
        #expect(RetainedObservationToken.liveCount == baseline)
    }

    @Test
    func windowRemovalAndSceneDisconnectCancelOwnedObservations() throws {
        let model = RetainedObservationModel()
        let controller = ViewController(view: View())
        let window = Window()
        window.setContentViewController(controller)
        let scene = WindowScene(inMemoryWindows: [window])

        let viewToken = controller.view.observe(model) { _, _ in }
        let controllerToken = controller.observe(model) { _, _ in }
        #expect(!viewToken.isCancelled)
        #expect(!controllerToken.isCancelled)

        #expect(scene.removeWindow(window))

        #expect(viewToken.isCancelled)
        #expect(controllerToken.isCancelled)

        let disconnectView = View()
        let disconnectWindow = Window()
        disconnectWindow.setContentView(disconnectView)
        scene.addWindow(disconnectWindow)
        let disconnectToken = disconnectView.observe(model) { _, _ in }
        #expect(!disconnectToken.isCancelled)

        try scene.disconnect()

        #expect(disconnectToken.isCancelled)
    }

    @Test
    func animatedUpdateIsEagerButCompletionWaitsForAcceptance()
        async throws
    {
        let sink = InMemoryCommitSink()
        let visualContext = try Context(
            contextID: 9_002,
            commitSink: sink)
        let publisher = ViewLayerPublisher(context: visualContext)
        let model = RetainedObservationModel()
        let view = View()
        var outcomes: [TransactionOutcome] = []
        let updates = ObservationUpdateLatch()

        let token = view.observe(
            model,
            configuration: .animated,
            update: { view, model in
                view.alphaValue = model.alpha
                updates.recordFirstUpdate()
            },
            completion: { _, outcome in
                outcomes.append(outcome)
            })
        _ = try publisher.publish(roots: [view])
        #expect(outcomes == [.completed])

        await updates.wait(forFirst: 2) { model.alpha = 0.25 }
        #expect(view.alphaValue == 0.25, "\(token.observationState)")
        #expect(outcomes == [.completed])

        _ = try publisher.publish(roots: [view])
        #expect(outcomes == [.completed, .completed])
        #expect(
            sink.transactions.last?.propertyUpdates.contains {
                $0.properties.opacity == 0.25
                    && $0.properties.actionPolicy == .default
            } == true)

        await updates.wait(forFirst: 3) { model.alpha = 0.5 }
        #expect(view.alphaValue == 0.5)
        token.cancel()
        _ = try publisher.publish(roots: [view])
        #expect(outcomes == [.completed, .completed])
    }

    @Test
    func sharedModelKeepsContextMutationAndTeardownIsolated() async {
        let firstContext = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        let secondContext = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        let firstParent = firstContext.construct { View() }
        let firstView = firstContext.construct { View() }
        let secondParent = secondContext.construct { View() }
        let secondView = secondContext.construct { View() }
        firstParent.addSubview(firstView)
        secondParent.addSubview(secondView)
        let model = RetainedObservationModel()
        let updates = ObservationUpdateLatch()

        _ = firstView.observe(model) { view, model in
            updates.recordFirstUpdate()
            view.isHidden = model.primary.isMultiple(of: 2)
        }
        _ = secondView.observe(model) { view, model in
            updates.recordSecondUpdate()
            view.isHidden = model.primary.isMultiple(of: 2)
        }

        await updates.wait(forFirst: 2, second: 2) {
            model.primary = 1
        }
        #expect(updates.firstUpdates == 2)
        #expect(updates.secondUpdates == 2)
        #expect(!firstView.isHidden)
        #expect(!secondView.isHidden)

        firstView.removeFromSuperview()
        await updates.wait(forFirst: 2, second: 3) {
            model.primary = 2
        }

        #expect(updates.firstUpdates == 2)
        #expect(updates.secondUpdates == 3)
        #expect(!firstView.isHidden)
        #expect(secondView.isHidden)
        #expect(firstView.uiContext === firstContext)
        #expect(secondView.uiContext === secondContext)
    }

    /// A wait keeps its turns while the main actor is held past its deadline:
    /// the update queued behind the hold still arrives before the wait
    /// gives up.
    @Test
    func aWaitOutlastsAHoldOfTheMainActor() async {
        let model = RetainedObservationModel()
        let view = View()
        let updates = ObservationUpdateLatch()
        var settled = 0

        _ = view.observe(model) { view, model in
            view.isHidden = model.primary != 0
            settled = model.primary
            updates.recordFirstUpdate()
        }

        await updates.wait(forFirst: 2, within: .milliseconds(50)) {
            model.primary = 1
            holdMainActor(for: .milliseconds(200))
        }
        #expect(updates.firstUpdates == 2)

        model.primary = 2
        holdMainActor(for: .milliseconds(200))
        await settleObservationBoundary(
            until: { settled == 2 }, within: .milliseconds(50))
        #expect(settled == 2)
    }

    /// Queues a job that keeps the main actor busy, as a synchronous test of
    /// another suite does.
    private func holdMainActor(for duration: Duration) {
        Task { @MainActor in
            let release = ContinuousClock().now.advanced(by: duration)
            while ContinuousClock().now < release {}
        }
    }

    @Test
    func repeatedCreationAndCancellationReturnsTokensToBaseline() async {
        let baseline = RetainedObservationToken.liveCount
        let parent = View()
        let model = RetainedObservationModel()

        for _ in 0..<128 {
            var view: View? = View()
            parent.addSubview(view!)
            var token: RetainedObservationToken? = view!.observe(model) {
                view, model in
                view.isHidden = model.primary != 0
            }
            view!.removeFromSuperview()
            #expect(token?.isCancelled == true)
            token = nil
            view = nil
        }

        // Fire the model once so Observation also drains any one-shot,
        // weak-token callbacks registered before cancellation.
        model.primary = 1
        await settleObservationBoundary(until: {
            RetainedObservationToken.liveCount == baseline
        })
        #expect(RetainedObservationToken.liveCount == baseline)
        #expect(parent.subviews.isEmpty)
    }
}
