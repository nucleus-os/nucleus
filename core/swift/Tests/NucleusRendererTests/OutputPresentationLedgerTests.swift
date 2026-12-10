import NucleusRenderModel
import Testing

@testable import NucleusRenderer

@Suite struct OutputPresentationLedgerTests {
    @Test func resourceCompletionRequiresEveryOutputToPresent() {
        var ledger = OutputPresentationLedger()
        ledger.attach(1)
        ledger.attach(2)

        #expect(!ledger.needsResourceGeneration(0, outputID: 1))
        #expect(ledger.needsResourceGeneration(1, outputID: 1))
        #expect(ledger.needsResourceGeneration(1, outputID: 2))

        ledger.acknowledge(
            1,
            treeRevision: 4,
            lockGeneration: 2,
            resourceGeneration: 1)
        #expect(!ledger.needsResourceGeneration(1, outputID: 1))
        #expect(ledger.needsResourceGeneration(1, outputID: 2))

        ledger.acknowledge(
            2,
            treeRevision: 4,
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
            7,
            treeRevision: 4,
            lockGeneration: 2,
            resourceGeneration: 1)

        let treeOnly = ledger.invalidation(
            outputID: 7,
            treeRevision: 5,
            lockGeneration: 2,
            resourceGeneration: 1)
        #expect(treeOnly.treeRevisionChanged)
        #expect(!treeOnly.forceFullDamage)

        let resource = ledger.invalidation(
            outputID: 7,
            treeRevision: 4,
            lockGeneration: 2,
            resourceGeneration: 2)
        #expect(resource.resourceGenerationChanged)
        #expect(resource.forceFullDamage)

        let lock = ledger.invalidation(
            outputID: 7,
            treeRevision: 4,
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
            ledger.acknowledge(
                output, treeRevision: store.revision, lockGeneration: 0, resourceGeneration: 0)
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
