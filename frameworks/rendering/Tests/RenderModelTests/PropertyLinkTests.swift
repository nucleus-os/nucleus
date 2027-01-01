import BitmeadowAnimation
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
                inputs: [.property(LayerProperty(source, followed))], expression: expression))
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

    // MARK: Loops

    private func loop(_ layer: UInt64, _ property: LinkedProperty = .translationX)
        -> PropertyLinkChange
    {
        PropertyLinkChange(
            layer: layer, property: property,
            link: PropertyLink(
                inputs: [.cycle(PropertyCycle(period: 1_000_000_000))],
                expression: .input() * .constant(100)))
    }

    @Test func aLoopMovesWithTimeAlone() throws {
        let store = try store()
        try commit(store, [loop(2, .positionX)])
        #expect(store.evaluateAnimations(atPresentationNs: ns(3.25)))
        #expect(store.tree.get(2)?.effectivePosition().x == 25)
        let scene = try #require(store.publish())
        #expect(scene.isAnimating)
        // Long after the store last heard of it.
        let sample = try #require(scene.samplingAnimations(at: ns(86_400.5)))
        #expect(sample.tree.get(2)?.effectivePosition().x == 50)
        // It never ends, so there is no end to wake the UI for.
        #expect(store.nextAnimationEndNanoseconds == nil)
        try commit(store, [PropertyLinkChange(layer: 2, property: .positionX, link: nil)])
        #expect(!store.hasActiveAnimations)
        #expect(store.publish()?.samplingAnimations(at: ns(90_000)) == nil)
    }

    /// Frames in between take their own times from the publication, so the
    /// tree and its revision change only at an animation's start and end.
    @Test func framesChangeTheTreeOnlyWhereAnAnimationStartsOrEnds() throws {
        let store = try store()
        try commit(store, [loop(2)])
        glide(store, 1, to: 100)
        let added = store.revision
        store.prepareFrame(atPresentationNs: ns(1))
        let started = store.revision
        #expect(started > added)
        let first = try #require(y(store.presentedTree, 1))
        store.prepareFrame(atPresentationNs: ns(1.5))
        let later = try #require(y(store.presentedTree, 1))
        #expect(later > first && later < 100)
        // Another display, whose frame is seen earlier.
        store.prepareFrame(atPresentationNs: ns(1.25))
        let earlier = try #require(y(store.presentedTree, 1))
        #expect(earlier > first && earlier < later)
        #expect(store.revision == started)
        #expect(y(store.tree, 1) == first)
        // A reader without a time of its own sees the frame prepared last.
        store.settleOnPreparedFrame()
        #expect(y(store.tree, 1) == earlier)
        let settled = store.revision
        store.prepareFrame(atPresentationNs: ns(2.1))
        #expect(store.revision > settled)
        #expect(y(store.tree, 1) == 100)
        let ended = store.revision
        store.prepareFrame(atPresentationNs: ns(2.5))
        #expect(store.revision == ended, "a loop alone changes nothing")
    }

    @Test func aLoopLetsOtherAnimationsComplete() throws {
        let store = try store()
        try commit(store, [loop(2)])
        glide(store, 1, to: 100)
        store.evaluateAnimations(atPresentationNs: ns(1))
        #expect(store.nextAnimationEndNanoseconds != nil)
        store.evaluateAnimations(atPresentationNs: ns(2.1))
        #expect(y(store.tree, 1) == 100)
        #expect(store.tree.get(1)?.isInMotion == false)
        #expect(store.hasActiveAnimations)
    }

    /// Layers 1 to 4, each inside the one before. 2 clips to 100 by 100 and
    /// scrolls, and 4 loops within 3.
    private func nested() throws -> RetainedTreeStore {
        let store = try store()
        try commit(store, [loop(4)]) {
            for id in 2...4 as ClosedRange<UInt64> {
                $0.inserted.append(LayerInserted(nodeId: id, parentId: id - 1, index: 0))
            }
            var clip = LayerPropertyUpdate(nodeId: 2)
            clip.clip = .some(
                RenderClip(
                    rect: (0, 0, 100, 100), radii: (0, 0, 0, 0), antiAlias: false,
                    transform: .identity))
            $0.propertyUpdates.append(clip)
        }
        return store
    }

    private func set(
        _ store: RetainedTreeStore, _ layer: UInt64, _ edit: (inout LayerPropertyUpdate) -> Void
    ) throws {
        try commit(store, []) {
            var update = LayerPropertyUpdate(nodeId: layer)
            edit(&update)
            $0.propertyUpdates.append(update)
        }
    }

    @Test func aLoopNobodySeesAsksForNoFrames() throws {
        let store = try nested()
        #expect(store.hasActiveAnimations)
        for (offset, shows) in [(99, true), (100, false), (-99, true), (-100, false), (0, true)]
            as [(Float, Bool)]
        {
            try set(store, 2) { $0.scrollOffset = Point2D(x: 0, y: offset) }
            #expect(store.hasActiveAnimations == shows, "scrolled by \(offset)")
        }
        for layer in 1...4 as ClosedRange<UInt64> {
            try set(store, layer) { $0.opacity = 0 }
            #expect(!store.hasActiveAnimations, "layer \(layer) is transparent")
            try set(store, layer) { $0.opacity = 1 }
            #expect(store.hasActiveAnimations)
        }
        try commit(store, []) { $0.detached.append(LayerDetached(nodeId: 3)) }
        #expect(!store.hasActiveAnimations)
    }

    @Test func aHiddenLoopCountsWhenSomethingShownFollowsIt() throws {
        let store = try nested()
        try commit(store, [loop(4, .opacity), change(1, .positionY, follows: 4, .opacity)]) {
            var update = LayerPropertyUpdate(nodeId: 2)
            update.scrollOffset = Point2D(x: 0, y: 500)
            $0.propertyUpdates.append(update)
            $0.linkChanges.append(
                PropertyLinkChange(layer: 4, property: .translationX, link: nil))
        }
        #expect(store.hasActiveAnimations)
        try commit(store, [PropertyLinkChange(layer: 1, property: .positionY, link: nil)])
        #expect(!store.hasActiveAnimations)
    }

    @Test func aCycleNeedsAPeriod() throws {
        var transaction = Transaction(contextId: Self.context)
        transaction.linkChanges = [
            PropertyLinkChange(
                layer: 1, property: .opacity,
                link: PropertyLink(
                    inputs: [.cycle(PropertyCycle(period: 0))], expression: .input()))
        ]
        guard case .failure(.link(.invalid)) = try store().ingest(transaction) else {
            Issue.record("a cycle without a period was accepted")
            return
        }
    }
}
