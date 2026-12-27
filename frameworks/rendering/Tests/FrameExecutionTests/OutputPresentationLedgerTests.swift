import RenderModel
import Testing

@testable import FrameExecution

@Suite struct OutputPresentationLedgerTests {
    @Test func outputRenderGateTreatsCursorAndInitialFrameAsIndependentDemand() {
        #expect(
            !OutputPresentationLedger.shouldRenderOutput(
                hasPendingDamage: false, forced: false,
                wantsPresent: false, needsInitialFrame: false))
        #expect(
            OutputPresentationLedger.shouldRenderOutput(
                hasPendingDamage: false, forced: false,
                wantsPresent: true, needsInitialFrame: false))
        #expect(
            OutputPresentationLedger.shouldRenderOutput(
                hasPendingDamage: false, forced: false,
                wantsPresent: false, needsInitialFrame: true))
    }

    @Test @MainActor func presentationRevisionsAreAcknowledgedPerOutput() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var create = Transaction(contextId: compositorContextId)
        create.created = [LayerCreated(nodeId: 7, kind: .container)]
        try store.ingest(create).get()
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        ledger.attach(2)
        ledger.publish(try #require(store.publish()))
        #expect(ledger.needsTreeRevision(store.revision, outputID: 1))
        #expect(ledger.needsTreeRevision(store.revision, outputID: 2))
        #expect(ledger.needsResourceGeneration(5, outputID: 1))
        #expect(ledger.needsResourceGeneration(5, outputID: 2))

        ledger.acknowledge(
            ledger.entries[1]?.binding, treeRevision: store.revision, lockGeneration: 3,
            resourceGeneration: 5)
        #expect(!ledger.needsTreeRevision(store.revision, outputID: 1))
        #expect(ledger.needsTreeRevision(store.revision, outputID: 2))
        #expect(!ledger.everyOutputShows(store.revision))
        #expect(!ledger.needsLockGeneration(3, outputID: 1))
        #expect(ledger.needsLockGeneration(3, outputID: 2))
        #expect(!ledger.needsResourceGeneration(5, outputID: 1))
        #expect(ledger.needsResourceGeneration(5, outputID: 2))

        ledger.acknowledge(
            ledger.entries[2]?.binding, treeRevision: store.revision, lockGeneration: 3,
            resourceGeneration: 5)
        #expect(ledger.everyOutputShows(store.revision))
        #expect(!ledger.needsResourceGeneration(5, outputID: 2))
    }

    @Test @MainActor func stableHandleDamageWaitsForEachBinding() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        ledger.attach(2)
        func change(_ rect: RenderRect?) {
            var transaction = Transaction(contextId: compositorContextId)
            if rect == nil {
                transaction.created = [
                    LayerCreated(nodeId: 7, kind: .container, bounds: Bounds(w: 100, h: 100))
                ]
                transaction.inserted = [LayerInserted(nodeId: 7, parentId: 0, index: 0)]
            }
            var content = LayerPropertyUpdate(nodeId: 7)
            content.content = .external(ClientSurfaceID(raw: 41))
            content.contentDamage = rect.map { [$0] }
            transaction.propertyUpdates = [content]
            guard case .success = store.ingest(transaction) else {
                Issue.record("The scene rejected a content update")
                return
            }
            ledger.publish(store.publish()!)
        }
        func acknowledge(_ id: UInt64) {
            ledger.acknowledge(
                ledger.entries[id]?.binding, treeRevision: store.revision, lockGeneration: 0,
                resourceGeneration: 0)
        }
        change(nil)
        acknowledge(1)
        acknowledge(2)
        #expect(ledger.everyOutputShows(store.revision))
        let first = RenderRect(x: 10, y: 10, w: 10, h: 10)
        let second = RenderRect(x: 60, y: 40, w: 10, h: 20)
        change(first)
        acknowledge(2)
        ledger.publish(store.publish()!)
        #expect(ledger.entries[2]?.damage.isEmpty == true)
        #expect(ledger.entries[1]?.damage[7]?.localContentRect == first)
        change(second)
        #expect(ledger.entries[2]?.damage[7]?.localContentRect == second)
        #expect(ledger.entries[1]?.damage[7]?.localContentRects == [first, second])
        acknowledge(1)
        #expect(!ledger.everyOutputShows(store.revision))
        ledger.detach(2)
        #expect(ledger.everyOutputShows(store.revision))
        acknowledge(2)
        #expect(ledger.entries[2] == nil)
        #expect(ledger.everyOutputShows(store.revision))
        ledger.attach(2)
        #expect(ledger.needsTreeRevision(store.revision, outputID: 2))
        #expect(ledger.entries[2]?.damage.isEmpty == true)
        ledger.removeAll()
        #expect(!ledger.everyOutputShows(store.revision))
    }

    @Test @MainActor func lateAcceptanceCannotClearAReplacementOrNewerDamage() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        let stale = try #require(ledger.entries[1]?.binding)
        ledger.detach(1)
        ledger.attach(1)
        let current = try #require(ledger.entries[1]?.binding)
        var create = Transaction(contextId: compositorContextId)
        create.created = [LayerCreated(nodeId: 7, kind: .container)]
        try store.ingest(create).get()
        ledger.publish(store.publish()!)
        let revision = store.revision
        ledger.acknowledge(stale, treeRevision: revision, lockGeneration: 0, resourceGeneration: 0)
        #expect(ledger.needsTreeRevision(revision, outputID: 1))
        var change = Transaction(contextId: compositorContextId)
        var property = LayerPropertyUpdate(nodeId: 7)
        property.content = .external(ClientSurfaceID(raw: 41))
        change.propertyUpdates = [property]
        try store.ingest(change).get()
        ledger.publish(store.publish()!)
        ledger.acknowledge(
            current, treeRevision: revision, lockGeneration: 0, resourceGeneration: 0)
        #expect(ledger.entries[1]?.damage[7]?.flags.content == true)
        #expect(!ledger.everyOutputShows(store.revision))
        ledger.acknowledge(
            current, treeRevision: store.revision, lockGeneration: 2, resourceGeneration: 3)
        ledger.acknowledge(
            current, treeRevision: store.revision, lockGeneration: 1, resourceGeneration: 2)
        #expect(ledger.entries[1]?.lockGeneration == 2)
        #expect(ledger.everyOutputShows(store.revision))
    }

    @Test @MainActor func missedDeltaRequiresRepairAndExactAcceptance() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        var create = Transaction(contextId: compositorContextId)
        create.created = [LayerCreated(nodeId: 7, kind: .container)]
        try store.ingest(create).get()
        _ = store.publish()!
        ledger.publish(store.publish()!)
        let binding = try #require(ledger.entries[1]?.binding)
        ledger.acknowledge(
            binding, treeRevision: store.revision + 1, lockGeneration: 0, resourceGeneration: 0)
        #expect(ledger.entries[1]?.fullRepair == true)
        ledger.acknowledge(
            binding, treeRevision: store.revision, lockGeneration: 0, resourceGeneration: 0)
        #expect(ledger.entries[1]?.fullRepair == false)
    }

    /// The scene changes while a display decides on a frame. Acceptance keeps
    /// only the newer change to repair; a refusal leaves both.
    @Test(arguments: [true, false])
    @MainActor func aChangeDuringAnOfferOutlivesItsAnswer(accepted: Bool) throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        let binding = ledger.entries[1]?.binding
        func change(_ rect: RenderRect) throws {
            var transaction = Transaction(contextId: compositorContextId)
            var content = LayerPropertyUpdate(nodeId: 7)
            content.content = .external(ClientSurfaceID(raw: 41))
            content.contentDamage = [rect]
            transaction.propertyUpdates = [content]
            try store.ingest(transaction).get()
            ledger.publish(try #require(store.publish()))
        }
        func offer() {
            ledger.offer(
                binding, treeRevision: store.revision, lockGeneration: 0, resourceGeneration: 0)
        }
        var create = Transaction(contextId: compositorContextId)
        var layer = LayerCreated(nodeId: 7, kind: .container, bounds: Bounds(w: 100, h: 100))
        layer.initialContent = .external(ClientSurfaceID(raw: 41))
        create.created = [layer]
        create.inserted = [LayerInserted(nodeId: 7, parentId: 0, index: 0)]
        try store.ingest(create).get()
        ledger.publish(try #require(store.publish()))
        offer()
        ledger.settle(binding, accepted: true)

        let earlier = RenderRect(x: 10, y: 10, w: 10, h: 10)
        try change(earlier)
        let offered = store.revision
        offer()
        #expect(ledger.entries[1]?.damage.isEmpty == true)
        #expect(!ledger.everyOutputShows(offered))
        let newer = RenderRect(x: 60, y: 40, w: 10, h: 20)
        try change(newer)
        // One frame is offered at a time: this one changes nothing.
        offer()
        ledger.settle(binding, accepted: accepted)

        #expect(ledger.everyOutputShows(offered) == accepted)
        #expect(!ledger.everyOutputShows(store.revision))
        #expect(
            ledger.entries[1]?.damage[7]?.localContentRects
                == (accepted ? [newer] : [earlier, newer]))
        // The answer is given once.
        let settled = ledger.entries[1]
        ledger.settle(binding, accepted: true)
        #expect(ledger.entries[1] == settled)
        offer()
        ledger.settle(binding, accepted: true)
        #expect(ledger.everyOutputShows(store.revision))
        #expect(ledger.entries[1]?.damage.isEmpty == true)
    }

    /// A refused frame's painting may be cached or gone: its display's damage
    /// reaches back to both that one and the one before it.
    @Test(arguments: [true, false])
    @MainActor func damageNamesThePaintingsItReachesBackTo(accepted: Bool) throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        let binding = ledger.entries[1]?.binding
        func paint(_ handle: UInt64) throws {
            var transaction = Transaction(contextId: compositorContextId)
            var content = LayerPropertyUpdate(nodeId: 7)
            content.content = .paint(PaintContentHandle(raw: handle))
            content.contentDamage = [RenderRect(x: Float(handle), y: 0, w: 1, h: 1)]
            transaction.propertyUpdates = [content]
            try store.ingest(transaction).get()
            ledger.publish(try #require(store.publish()))
        }
        func offer() {
            ledger.offer(
                binding, treeRevision: store.revision, lockGeneration: 0, resourceGeneration: 0)
        }
        var create = Transaction(contextId: compositorContextId)
        var layer = LayerCreated(nodeId: 7, kind: .container, bounds: Bounds(w: 100, h: 100))
        layer.initialContent = .paint(PaintContentHandle(raw: 1))
        create.created = [layer]
        create.inserted = [LayerInserted(nodeId: 7, parentId: 0, index: 0)]
        try store.ingest(create).get()
        ledger.publish(try #require(store.publish()))
        offer()
        ledger.settle(binding, accepted: true)

        try paint(2)
        offer()
        try paint(3)
        ledger.settle(binding, accepted: accepted)
        #expect(
            ledger.entries[1]?.damage[7]?.paintings.map(\.raw) == (accepted ? [2] : [1, 2]))
    }

    @Test @MainActor func aRefusedRepairStaysARepair() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        let binding = ledger.entries[1]?.binding
        var create = Transaction(contextId: compositorContextId)
        create.created = [LayerCreated(nodeId: 7, kind: .container)]
        try store.ingest(create).get()
        _ = store.publish()
        ledger.publish(try #require(store.publish()))
        #expect(ledger.entries[1]?.fullRepair == true)
        ledger.offer(
            binding, treeRevision: store.revision, lockGeneration: 0, resourceGeneration: 0)
        #expect(ledger.entries[1]?.fullRepair == false)
        ledger.settle(binding, accepted: false)
        #expect(ledger.entries[1]?.fullRepair == true)
        #expect(ledger.entries[1]?.damage.isEmpty == true)
    }

    @Test func resourceCompletionRequiresEveryOutputToPresent() {
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        ledger.attach(2)

        #expect(!ledger.needsResourceGeneration(0, outputID: 1))
        #expect(ledger.needsResourceGeneration(1, outputID: 1))
        #expect(ledger.needsResourceGeneration(1, outputID: 2))

        ledger.acknowledge(
            ledger.entries[1]?.binding,
            treeRevision: 0,
            lockGeneration: 2,
            resourceGeneration: 1)
        #expect(!ledger.needsResourceGeneration(1, outputID: 1))
        #expect(ledger.needsResourceGeneration(1, outputID: 2))

        ledger.acknowledge(
            ledger.entries[2]?.binding,
            treeRevision: 0,
            lockGeneration: 2,
            resourceGeneration: 1)
        #expect(!ledger.needsResourceGeneration(1, outputID: 2))
        #expect(ledger.needsResourceGeneration(2, outputID: 1))
        #expect(ledger.needsResourceGeneration(2, outputID: 2))
    }

    @Test func resourceAndCompositionTransitionsForceAccumulatorRedraw() {
        var ledger = OutputPresentationLedger()
        ledger.attach(7)
        ledger.acknowledge(
            ledger.entries[7]?.binding,
            treeRevision: 0,
            lockGeneration: 2,
            resourceGeneration: 1)

        let treeOnly = ledger.invalidation(
            outputID: 7,
            treeRevision: 1,
            lockGeneration: 2,
            resourceGeneration: 1)
        #expect(treeOnly.treeRevisionChanged)
        #expect(!treeOnly.forceFullDamage)

        let resource = ledger.invalidation(
            outputID: 7,
            treeRevision: 0,
            lockGeneration: 2,
            resourceGeneration: 2)
        #expect(resource.resourceGenerationChanged)
        #expect(resource.forceFullDamage)

        let lock = ledger.invalidation(
            outputID: 7,
            treeRevision: 0,
            lockGeneration: 3,
            resourceGeneration: 1)
        #expect(lock.lockGenerationChanged)
        #expect(lock.forceFullDamage)
    }

    /// A motion made only of layer animations, with no commits behind it,
    /// draws a frame for every target on every output, the final values
    /// included: only the revision tells an output it has something new.
    @Test @MainActor func everyEvaluatedFrameOfAnAnimationNeedsEachOutput() {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var scene = Transaction(contextId: ContextID(raw: 1))
        scene.created = [LayerCreated(nodeId: 1, kind: .container, bounds: Bounds(w: 100, h: 100))]
        scene.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        guard case .success = store.ingest(scene) else {
            Issue.record("scene setup was rejected")
            return
        }
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        ledger.attach(2)
        func present(_ output: UInt64) {
            ledger.publish(store.publish()!)
            ledger.acknowledge(
                ledger.entries[output]?.binding, treeRevision: store.revision, lockGeneration: 0,
                resourceGeneration: 0)
        }
        present(1)
        present(2)
        // A still scene has nothing new for either output.
        store.evaluateAnimations(atPresentationNs: 1_000_000_000)
        #expect(!ledger.needsTreeRevision(store.revision, outputID: 1))

        store.addAnimation(
            layerId: 1,
            AnimationRecord(
                id: AnimationID(raw: 1), layerId: 1,
                animation: .spring(
                    SpringAnimation(
                        keyPath: .positionX, fromValue: 0, toValue: 300,
                        mass: 1, stiffness: 676, damping: 52)),
                beginTimePending: true))
        var target: UInt64 = 2_000_000_000
        var frames = 0
        while store.hasActiveAnimations {
            // Output 1 evaluates its target and presents; output 2 then has
            // values it has not shown.
            store.evaluateAnimations(atPresentationNs: target)
            #expect(ledger.needsTreeRevision(store.revision, outputID: 1))
            present(1)
            let sampled = store.revision
            store.evaluateAnimations(atPresentationNs: target)
            #expect(store.revision == sampled)
            #expect(!ledger.needsTreeRevision(sampled, outputID: 1))
            #expect(ledger.needsTreeRevision(store.revision, outputID: 2))
            present(2)
            frames += 1
            target += 8_333_333
            #expect(frames < 200)
        }
        // A 120 Hz output draws the whole spring, not its first frame.
        #expect(frames > 30)
        #expect(store.presentDirty)
    }
}

extension OutputPresentationLedger {
    /// The binding's display accepts a frame of these revisions.
    fileprivate mutating func acknowledge(
        _ binding: Binding?, treeRevision: UInt64, lockGeneration: UInt64,
        resourceGeneration: UInt64
    ) {
        offer(
            binding, treeRevision: treeRevision, lockGeneration: lockGeneration,
            resourceGeneration: resourceGeneration)
        settle(binding, accepted: true)
    }
}
