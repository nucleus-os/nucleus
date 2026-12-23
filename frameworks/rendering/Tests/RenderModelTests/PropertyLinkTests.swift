import NucleusAnimation
import Testing

@testable import RenderModel

@MainActor
@Suite struct PropertyLinkTests {
    private typealias Expression = PropertyExpression

    private static let context = ContextID(raw: 1)

    private func ns(_ seconds: Double) -> UInt64 { UInt64(seconds * 1_000_000_000) }

    /// Layers 1 to `count`, each a root.
    private func store(_ count: UInt64 = 4) throws -> RetainedTreeStore {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var transaction = Transaction(contextId: Self.context)
        for id in 1...count {
            var layer = LayerCreated(nodeId: id, kind: .container)
            layer.bounds = Bounds(w: 100, h: 100)
            transaction.created.append(layer)
            transaction.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
        }
        try store.ingest(transaction).get()
        return store
    }

    private func change(
        _ layer: UInt64, _ property: LinkedProperty, follows source: UInt64,
        _ followed: LinkedProperty, _ expression: Expression = .input()
    ) -> PropertyLinkChange {
        PropertyLinkChange(
            layer: layer, property: property,
            link: PropertyLink(
                inputs: [.init(layer: source, property: followed)], expression: expression))
    }

    private func commit(
        _ store: RetainedTreeStore, _ changes: [PropertyLinkChange],
        _ edit: (inout Transaction) -> Void = { _ in }
    ) throws {
        var transaction = Transaction(contextId: Self.context)
        transaction.linkChanges = changes
        edit(&transaction)
        try store.ingest(transaction).get()
    }

    private func move(_ store: RetainedTreeStore, _ layer: UInt64, toY y: Float) throws {
        try commit(store, []) {
            var update = LayerPropertyUpdate(nodeId: layer)
            update.position = Point2D(x: 0, y: y)
            $0.propertyUpdates.append(update)
        }
    }

    private func glide(_ store: RetainedTreeStore, _ layer: UInt64, id: UInt64 = 1, to: Float) {
        var record = AnimationRecord(
            id: AnimationID(raw: id), layerId: layer,
            animation: .basic(
                BasicAnimation(
                    keyPath: .positionY, fromValue: 0, toValue: to, duration: 1,
                    timingFunction: .linear)))
        record.beginTimePending = true
        store.addAnimation(layerId: layer, record)
    }

    private func y(_ tree: LayerTree?, _ layer: UInt64) -> Float? {
        tree?.get(layer)?.effectivePosition().y
    }

    @Test func aChainFollowsWhatTheModelSays() throws {
        let store = try store()
        // Given out of order: 3 follows 2, which follows 1.
        try commit(
            store,
            [
                change(3, .opacity, follows: 2, .positionY, .input() * .constant(0.01)),
                change(2, .positionY, follows: 1, .positionY, .input() + .constant(10)),
            ])
        #expect(y(store.tree, 2) == 10)
        try move(store, 1, toY: 30)
        #expect(y(store.tree, 2) == 40)
        #expect(store.tree.get(3)?.effectiveOpacity() == 0.4)
        // The followers' own values are untouched, and show once unlinked.
        #expect(store.tree.get(2)?.model.properties.position.y == 0)
        try commit(store, [PropertyLinkChange(layer: 2, property: .positionY, link: nil)])
        #expect(y(store.tree, 2) == 0)
        #expect(store.tree.get(3)?.effectiveOpacity() == 0)
        #expect(store.tree.links.count == 1)
    }

    @Test func eachDisplaySamplesFollowersAtItsOwnTime() throws {
        let store = try store()
        try commit(
            store,
            [
                change(2, .positionY, follows: 1, .positionY, .input() * .constant(2)),
                change(3, .translationY, follows: 2, .positionY),
            ])
        glide(store, 1, to: 100)
        store.evaluateAnimations(atPresentationNs: ns(1))
        store.markPresented()
        let scene = try #require(store.publish())
        for (time, expected) in [(1.25, 50), (1.75, 150), (1.5, 100)] as [(Double, Float)] {
            let sample = try #require(scene.samplingAnimations(at: ns(time)))
            #expect(abs(try #require(y(sample.tree, 2)) - expected) < 0.01)
            let shown = try #require(sample.tree.get(3)).composedTransform().mapRect(0, 0, 1, 1)
            #expect(abs(shown.y - expected) < 0.01)
            #expect(sample.tree.get(3)?.isInMotion == true)
        }
        // The publication and the store keep what they had.
        #expect(y(scene.tree, 2) == 0)
        #expect(store.tree.get(4)?.isInMotion == false)
    }

    @Test func aFollowerRestsWhereItsSourceDoes() throws {
        let store = try store()
        try commit(store, [change(2, .positionY, follows: 1, .positionY)])
        glide(store, 1, to: 100)
        store.evaluateAnimations(atPresentationNs: ns(1))
        #expect(store.evaluateAnimations(atPresentationNs: ns(1.5)))
        #expect(y(store.tree, 2) == 50)
        // Replaced on the way: one motion, and the follower is never apart.
        glide(store, 1, id: 2, to: 20)
        for step in 0...10 {
            store.evaluateAnimations(atPresentationNs: ns(1.5 + Double(step) * 0.11))
            #expect(y(store.tree, 2) == y(store.tree, 1))
        }
        #expect(!store.hasActiveAnimations)
        #expect(y(store.tree, 2) == 20)
        #expect(store.tree.get(2)?.isInMotion == false)
    }

    @Test func aLinkCoversTheFollowersOwnAnimation() throws {
        let store = try store()
        glide(store, 2, to: 100)
        try commit(store, [change(2, .positionY, follows: 1, .positionY)])
        store.evaluateAnimations(atPresentationNs: ns(1))
        store.evaluateAnimations(atPresentationNs: ns(1.5))
        #expect(y(store.tree, 2) == 0)
        try commit(store, [PropertyLinkChange(layer: 2, property: .positionY, link: nil)])
        #expect(y(store.tree, 2) == 50)
    }

    @Test func aFollowerOutlivesWhatItFollows() throws {
        let store = try store()
        try commit(
            store,
            [
                change(2, .positionY, follows: 1, .positionY, .input() + .constant(10)),
                change(3, .positionY, follows: 2, .positionY),
            ])
        try commit(store, []) { $0.removed.append(LayerRemoved(nodeId: 1)) }
        #expect(y(store.tree, 2) == 0)
        #expect(y(store.tree, 3) == 0)
        // The links of a layer that is gone go with it.
        try commit(store, []) { $0.removed.append(LayerRemoved(nodeId: 2)) }
        #expect(store.tree.links.count == 1)
        #expect(store.tree.get(3)?.effectivePosition().y == 0)
    }

    @Test func whatCannotBeFollowedLeavesTheSceneAlone() throws {
        let store = try store()
        try commit(store, [change(2, .positionY, follows: 1, .positionY)])
        let revision = store.revision
        func reject(_ changes: [PropertyLinkChange], _ error: PropertyLinkError) {
            var transaction = Transaction(contextId: Self.context)
            transaction.linkChanges = changes
            transaction.removed.append(LayerRemoved(nodeId: 4))
            guard case .failure(.link(error)) = store.ingest(transaction) else {
                Issue.record("\(changes) was accepted")
                return
            }
        }
        reject([change(1, .positionY, follows: 2, .positionY)], .cycle)
        reject([change(3, .opacity, follows: 3, .opacity)], .cycle)
        reject(
            [
                change(1, .positionY, follows: 3, .width),
                change(3, .width, follows: 2, .positionY),
            ], .cycle)
        reject([change(3, .opacity, follows: 2, .translationX)], .invalid)
        reject([change(3, .opacity, follows: 2, .opacity, .input(1))], .invalid)
        reject([change(9, .opacity, follows: 2, .opacity)], .missingLayer)
        #expect(store.revision == revision)
        #expect(store.tree.get(4) != nil)
        #expect(store.tree.links.count == 1)
        // Two properties of two layers may follow each other's other one.
        try commit(store, [change(1, .positionX, follows: 2, .positionY)])
        #expect(store.tree.links.count == 2)
    }

    @Test func aValueThatOverflowsShowsTheModel() throws {
        let store = try store()
        try commit(
            store,
            [change(2, .positionY, follows: 1, .positionY, .input() * .constant(1e300))])
        try move(store, 1, toY: 1)
        #expect(y(store.tree, 2) == 0)
        try commit(store, [change(2, .opacity, follows: 1, .positionY, .constant(7))])
        #expect(store.tree.get(2)?.effectiveOpacity() == 1)
    }

    @Test func nothingFollowedMeansNothingEvaluated() throws {
        let store = try store()
        try commit(store, [change(2, .positionY, follows: 1, .positionY)])
        store.markPresented()
        try move(store, 3, toY: 40)
        #expect(store.tree.layers.changed == [3])
        // Moving without changing what the follower shows leaves it alone too.
        try commit(
            store,
            [change(2, .positionY, follows: 1, .positionY, .minimum(.input(), .constant(0)))])
        store.markPresented()
        try move(store, 1, toY: 5)
        #expect(store.tree.layers.changed == [1])
    }

    @Test func aLongChainIsEvaluatedInOrder() throws {
        let store = try store(400)
        try commit(
            store,
            (2...400).reversed().map {
                change($0, .positionY, follows: $0 - 1, .positionY, .input() + .constant(1))
            })
        try move(store, 1, toY: 1)
        #expect(y(store.tree, 400) == 400)
    }
}
