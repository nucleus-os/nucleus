import Testing

@testable import RenderModel

@MainActor
@Suite struct RetainedTreeStoreTests {
    @Test func heldPublicationSurvivesSparseEditsAndRemoval() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var setup = Transaction(contextId: compositorContextId)
        for id in UInt64(1)...2048 {
            setup.created.append(LayerCreated(nodeId: id, kind: .container))
            setup.inserted.append(
                LayerInserted(nodeId: id, parentId: id == 1 ? 0 : 1, index: UInt32(id)))
        }
        try store.ingest(setup).get()
        let first = store.publish(
            rootLayers: [7: [1]], lockComposition: [7: [compositorContextId]], lockGeneration: 3)!
        #expect(first.allowedContexts(on: 8) == [])
        #expect(first.allowedContexts(on: 7) == [compositorContextId])
        #expect(first.rootLayers[7] == [1])
        #expect(first.changed.count == 2048)
        let opacity = first.tree.get(2)?.effectiveOpacity()
        for i in 1...100 {
            var edit = Transaction(contextId: compositorContextId)
            var property = LayerPropertyUpdate(nodeId: 2)
            property.opacity = Float(i) / 200
            edit.propertyUpdates = [property]
            try store.ingest(edit).get()
        }
        let second = store.publish()!
        #expect(second.baseRevision == first.revision)
        #expect(second.changed == [2])
        let detached = try #require(second.tree.layers.detachedStorage(from: first.tree.layers))
        #expect(detached.records == 15)
        #expect(detached.pages <= 16)
        #expect(second.tree.get(2)?.effectiveOpacity() == 0.5)
        #expect(first.tree.get(2)?.effectiveOpacity() == opacity)
        #expect(store.publish()!.changed.isEmpty)
        var move = Transaction(contextId: compositorContextId)
        move.inserted = [LayerInserted(nodeId: 2, parentId: 3, index: 0)]
        try store.ingest(move).get()
        let third = store.publish()!
        #expect(third.changed == [1, 2, 3])
        #expect(third.tree.get(3)?.children == [2])
        #expect(second.tree.get(1)?.children.first == 2)
        var remove = Transaction(contextId: compositorContextId)
        remove.removed = [LayerRemoved(nodeId: 3)]
        try store.ingest(remove).get()
        let final = store.publish()!
        #expect(final.tree.get(2) == nil)
        #expect(final.changed == [1, 2, 3])
        #expect(third.tree.get(2)?.parent == 3)
        #expect(first.tree.get(1)?.children.count == 2047)
    }

    @Test func sparseIDsSplitAndRejoinWithoutAliasingPublishedRecords() {
        var table = LayerTable()
        var keys: [UInt64] = [0, 1, 15, 16, 255, 256, UInt64.max, 1 << 63]
        var seed: UInt64 = 0x987654321
        for _ in 0..<1024 {
            seed = seed &* 6364136223846793005 &+ 1
            keys.append(seed)
        }
        for id in keys { table[id] = Layer(id: id, kind: .container) }
        let original = table
        for id in keys.reversed() {
            #expect(table[id]?.id == id)
            #expect(table.removeValue(forKey: id)?.id == id)
            #expect(table[id] == nil)
        }
        #expect(table.isEmpty)
        #expect(table.changed.isEmpty)
        #expect(original.keys == keys.sorted())
        for id in keys { #expect(original[id]?.id == id) }
    }

    @Test func pagedOrderMatchesArrayAcrossSplitsAndDeletion() {
        var order: LayerOrder = []
        var expected = [UInt64]()
        var seed: UInt64 = 42
        for id in UInt64(1)...4096 {
            seed = seed &* 6364136223846793005 &+ 1
            let index = Int(seed % id)
            order.insert(id, at: index)
            expected.insert(id, at: index)
        }
        let old = order
        for divisor in UInt64(2)...19 {
            order.removeAll { $0.isMultiple(of: divisor) }
            expected.removeAll { $0.isMultiple(of: divisor) }
            #expect(order.elementsEqual(expected))
        }
        #expect(old.count == 4096)
        #expect(Set(old) == Set(UInt64(1)...4096))
    }

    @Test func removingAnAncestorCancelsEachDescendantAnimationOnce() {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var completions: [PresentationCompletionEvent] = []
        let observer = store.addCompletionObserver { completions.append($0) }
        defer { store.removeCompletionObserver(observer) }
        var setup = Transaction(contextId: ContextID(raw: 1))
        for id in UInt64(1)...3 {
            setup.created.append(LayerCreated(nodeId: id, kind: .container))
            setup.inserted.append(LayerInserted(nodeId: id, parentId: id - 1, index: 0))
            setup.animationsAdded.append(
                AnimationRecord(
                    id: AnimationID(raw: id), layerId: id,
                    animation: .basic(BasicAnimation(keyPath: .opacity, fromValue: 0, toValue: 1)),
                    completionToken: CompletionToken(raw: id)))
        }
        store.ingest(setup)
        _ = store.drainAnimationEvents()
        var removal = Transaction(contextId: setup.contextId)
        removal.removed = [1, 2, 2].map { LayerRemoved(nodeId: $0) }
        store.ingest(removal)
        let cancelled = store.drainAnimationEvents().compactMap { event -> UInt64? in
            guard case .stopped(_, let layer, _, _, _, false, .layerRemoved) = event else {
                return nil
            }
            return layer
        }
        #expect(cancelled.sorted() == [1, 2, 3])
        #expect(completions.isEmpty)
        store.markPresented()
        let expected = [1, 2, 3].map { PresentationCompletionEvent(token: $0, outcome: .cancelled) }
        #expect(completions == expected)
    }

    @Test func overlappingCompletionGroupsWaitForTheirOwnLastAnimation() {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var events: [PresentationCompletionEvent] = []
        let observer = store.addCompletionObserver { events.append($0) }
        defer { store.removeCompletionObserver(observer) }
        var transaction = Transaction(contextId: ContextID(raw: 1))
        for (index, token) in [UInt64(1), 1, 2, 0, 1].enumerated() {
            let id = UInt64(index + 1)
            transaction.created.append(LayerCreated(nodeId: id, kind: .container))
            transaction.animationsAdded.append(
                AnimationRecord(
                    id: AnimationID(raw: id), layerId: id,
                    animation: .basic(
                        BasicAnimation(
                            keyPath: .opacity, fromValue: 0, toValue: 1,
                            duration: id == 5 ? 2 : 1)),
                    completionToken: CompletionToken(raw: token)))
        }
        store.ingest(transaction)
        #expect(store.publish()!.damage.count == 5)
        #expect(store.publish()!.damage.isEmpty)
        #expect(store.evaluateAnimations(atPresentationNs: 1_000_000_000))
        #expect(events.isEmpty)
        store.markPresented()
        #expect(events == [PresentationCompletionEvent(token: 2, outcome: .completed)])
        #expect(!store.evaluateAnimations(atPresentationNs: 2_000_000_000))
        store.markPresented()
        store.markPresented()
        #expect(
            events == [
                PresentationCompletionEvent(token: 2, outcome: .completed),
                PresentationCompletionEvent(token: 1, outcome: .completed),
            ])
    }

    @Test func retainedTreeStore() {
        let ctx = ContextID(raw: 1)
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())

        // --- fresh store: empty, clean, revision 0 ---
        #expect(store.revision == 0, "initial-revision")
        #expect(!store.presentDirty, "initial-clean")
        #expect(store.snapshot().layers.isEmpty, "initial-empty")
        #expect(!store.hasPendingDamage, "initial-no-damage")

        // --- empty transaction is a no-op: no revision bump, stays clean ---
        store.ingest(Transaction(contextId: ctx))
        #expect(store.revision == 0, "empty-ingest-no-bump")
        #expect(!store.presentDirty, "empty-ingest-clean")

        // --- first real ingest: tree populated, revision bumped, dirty + damaged ---
        var t = Transaction(contextId: ctx)
        var root = LayerCreated(nodeId: 1, kind: .container)
        root.bounds = Bounds(w: 200, h: 200)
        t.created.append(root)
        var child = LayerCreated(nodeId: 2, kind: .container)
        child.bounds = Bounds(w: 100, h: 100)
        child.initialContent = .paint(PaintContentHandle(raw: 9))
        t.created.append(child)
        t.inserted.append(LayerInserted(nodeId: 1, parentId: 0, index: 0))
        t.inserted.append(LayerInserted(nodeId: 2, parentId: 1, index: 0))
        store.ingest(t)
        #expect(store.revision == 1, "ingest-revision-bump")
        #expect(store.presentDirty, "ingest-dirty")
        #expect(store.hasPendingDamage, "ingest-pending-damage")
        #expect(store.snapshot().roots(for: ctx) == [1], "ingest-root")
        #expect(store.snapshot().get(2)?.parent == 1, "ingest-child-parent")
        #expect(
            store.snapshot().get(2)?.model.content == .paint(PaintContentHandle(raw: 9)),
            "ingest-content")

        // A handed-out value snapshot remains isolated from the live store even
        // though the store now mutates its own dictionary values in place.
        var isolatedSnapshot = store.snapshot()
        isolatedSnapshot.layers[2]?.model.properties.position = Point2D(x: 90, y: 45)
        #expect(isolatedSnapshot.get(2)?.model.properties.position == Point2D(x: 90, y: 45))
        #expect(store.snapshot().get(2)?.model.properties.position == Point2D())

        // --- markPresented clears the dirty flag and every node's damage ---
        store.markPresented()
        #expect(!store.presentDirty, "presented-clean")
        #expect(!store.hasPendingDamage, "presented-damage-cleared")
        // The tree itself is unchanged — only damage bookkeeping was reset.
        #expect(
            store.snapshot().get(2)?.model.content == .paint(PaintContentHandle(raw: 9)),
            "presented-keeps-content")
        #expect(store.revision == 1, "presented-keeps-revision")

        // --- a second commit re-dirties and re-damages, revision advances ---
        var t2 = Transaction(contextId: ctx)
        var move = LayerPropertyUpdate(nodeId: 2)
        move.position = Point2D(x: 25, y: 25)
        t2.propertyUpdates.append(move)
        store.ingest(t2)
        #expect(store.revision == 2, "second-revision-bump")
        #expect(store.presentDirty, "second-dirty")
        #expect(store.hasPendingDamage, "second-pending-damage")
        #expect(
            store.snapshot().get(2)?.model.properties.position == Point2D(x: 25, y: 25),
            "second-position")

        // --- removal folds through too ---
        var t3 = Transaction(contextId: ctx)
        t3.removed.append(LayerRemoved(nodeId: 2))
        store.ingest(t3)
        #expect(store.revision == 3, "remove-revision-bump")
        #expect(store.snapshot().get(2) == nil, "remove-gone")
        #expect(store.snapshot().get(1)?.children == [], "remove-unwired")
    }
}
