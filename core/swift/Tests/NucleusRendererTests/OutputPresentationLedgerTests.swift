import NucleusRenderModel
import Testing

@testable import NucleusRenderer

@Suite struct OutputPresentationLedgerTests {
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
            content.contentDamage = rect
            transaction.propertyUpdates = [content]
            guard case .success = store.ingest(transaction) else {
                Issue.record("The scene rejected a content update")
                return
            }
            ledger.publish(from: store)
        }
        func acknowledge(_ id: UInt64) {
            ledger.acknowledge(
                id, treeRevision: store.revision, lockGeneration: 0, resourceGeneration: 0)
        }
        change(nil)
        acknowledge(1)
        acknowledge(2)
        #expect(ledger.finishPresentedRevision(store.revision, in: store))
        let previous = store.revision
        let first = RenderRect(x: 10, y: 10, w: 10, h: 10)
        let second = RenderRect(x: 60, y: 40, w: 10, h: 20)
        change(first)
        acknowledge(2)
        ledger.publish(from: store)
        #expect(ledger.entries[2]?.damage.isEmpty == true)
        #expect(ledger.entries[1]?.damage[7]?.localContentRect == first)
        change(second)
        #expect(ledger.entries[2]?.damage[7]?.localContentRect == second)
        #expect(
            ledger.entries[1]?.damage[7]?.localContentRect == RenderRect(x: 10, y: 10, w: 60, h: 50)
        )
        acknowledge(1)
        #expect(!ledger.allPresented(treeRevision: store.revision))
        #expect(!ledger.finishPresentedRevision(store.revision, in: store))
        ledger.detach(2)
        #expect(!ledger.finishPresentedRevision(previous, in: store))
        #expect(store.presentDirty)
        #expect(ledger.finishPresentedRevision(store.revision, in: store))
        #expect(!store.presentDirty)
        acknowledge(2)
        #expect(ledger.entries[2] == nil)
        #expect(ledger.allPresented(treeRevision: store.revision))
        ledger.attach(2)
        #expect(ledger.needsTreeRevision(store.revision, outputID: 2))
        #expect(ledger.entries[2]?.damage.isEmpty == true)
        ledger.removeAll()
        #expect(!ledger.finishPresentedRevision(store.revision, in: store))
    }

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
