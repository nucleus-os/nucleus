import BitmeadowGraphics
@testable import RenderModel
import Testing

@MainActor
@Suite struct CompiledSceneTests {
    private func populate(_ store: RetainedTreeStore, count: Int) throws {
        var tx = Transaction(contextId: compositorContextId)
        for id in UInt64(1)...UInt64(count) {
            var layer = PresentationWalkTests.layer(
                id, x: Float(id % 13), y: Float(id % 17), w: 8.25, h: 6)
            if id > 2 { layer.initialContent = .external(ClientSurfaceID(raw: UInt32(id))) }
            tx.created.append(layer)
            tx.inserted.append(LayerInserted(nodeId: id, parentId: id <= 2 ? 0 : 1, index: .max))
        }
        try store.ingest(tx).get()
    }

    @Test func skippedPagesAndSourceIdentity() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try populate(store, count: 1024)
        let scene = CompiledScene()
        let paints = store.resourceHost.paintContents
        let first = store.publish()!
        #expect(scene.update(first, paints: paints) == 1024)
        #expect(scene.update(first, paints: paints) == 0)
        let high = UInt64(1) << 60
        var split = Transaction(contextId: compositorContextId)
        split.created = [PresentationWalkTests.layer(high, x: 0, y: 0, w: 4, h: 4)]
        split.inserted = [LayerInserted(nodeId: high, parentId: 1, index: 500)]
        try store.ingest(split).get()
        _ = store.publish()!
        var edit = Transaction(contextId: compositorContextId)
        var move = LayerPropertyUpdate(nodeId: 1)
        move.position = Point2D(x: 5, y: 2)
        edit.propertyUpdates = [move]
        try store.ingest(edit).get()
        let later = store.publish()!
        #expect(scene.update(later, paints: paints) <= 17)
        #expect(scene.view.tree.get(high)?.parent == 1)
        #expect(scene.update(first, paints: paints) <= 17)
        #expect(scene.view.tree.get(high) == nil)
        let other = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try populate(other, count: 3)
        #expect(scene.update(other.publish()!, paints: other.resourceHost.paintContents) == 3)
        #expect(scene.view.tree.layers.count == 3)
    }

    @Test(arguments: [128, 1024])
    func animationSamplesRecompileOnlyMotionAndItsFollowers(_ count: Int) throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try populate(store, count: count)
        var links = Transaction(contextId: compositorContextId)
        links.linkChanges = [
            PropertyLinkChange(
                layer: 90, property: .positionX,
                link: .init(inputs: [.property(.init(3, .positionX))], expression: .input()))
        ]
        try store.ingest(links).get()
        store.addAnimation(
            layerId: 3,
            AnimationRecord(
                id: AnimationID(raw: 1), layerId: 3,
                animation: .basic(
                    BasicAnimation(
                        keyPath: .positionX, fromValue: 3, toValue: 35, duration: 1,
                        timingFunction: .linear))))
        let base = try #require(store.publish())
        let scene = CompiledScene()
        let paints = store.resourceHost.paintContents
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 64, height: 64),
                pixelSize: .init(width: 64, height: 64), fractionalScale: 1))
        let frame = FrameInfo(outputId: 1, width: 64, height: 64)
        var previous: [LayerAppearance: DrawnAppearance]?
        func check(_ snapshot: RenderSnapshot, visits: Int) {
            let visited = scene.update(snapshot, paints: paints)
            #expect(visited == visits)
            let plan = scene.view.buildFramePlan(
                damage: snapshot.damage, target: target, frame: frame)
            let fresh = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, damage: snapshot.damage, target: target, frame: frame)
            #expect(plan.drawn == fresh.drawn)
            #expect(plan.clientDraws == fresh.clientDraws)
            let actual = plan.damage(since: previous, preservesContents: true)
            let reference = fresh.damage(since: previous, preservesContents: true)
            #expect(actual.presented == reference.presented && actual.repair == reference.repair)
            previous = fresh.drawn
        }

        check(base, visits: count)
        let early = try #require(base.samplingAnimations(at: 250_000_000))
        let late = try #require(base.samplingAnimations(at: 750_000_000))
        check(late, visits: 2)
        let held = scene.view
        check(early, visits: 2)
        #expect(
            held.tree.get(3)?.effectivePosition() != scene.view.tree.get(3)?.effectivePosition())
        let copied = try #require(scene.view.tree.layers.detachedStorage(from: held.tree.layers))
        // The first leaf has IDs 1–15, the follower's leaf has IDs 80–95.
        #expect(copied.records == 31)
        #expect(copied.pages <= 32)
        let sampled = try #require(early.tree.layers.detachedStorage(from: base.tree.layers))
        #expect(sampled.records == copied.records)
        let replay = held.buildFramePlan(target: target, frame: frame)
        let fresh = PresentationWalk.buildFramePlan(tree: late.tree, target: target, frame: frame)
        #expect(replay.drawn == fresh.drawn)
        check(base, visits: 2)
        check(base, visits: 0)

        // The next model delta and the last sample can touch disjoint layers.
        check(late, visits: 2)
        var edit = Transaction(contextId: compositorContextId)
        var move = LayerPropertyUpdate(nodeId: UInt64(count - 1))
        move.position = Point2D(x: 7, y: 17)
        edit.propertyUpdates = [move]
        try store.ingest(edit).get()
        check(try #require(store.publish()), visits: 3)
    }

    @Test func sampledClipsSurviveAReplacedBranch() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try populate(store, count: 128)
        let paints = store.resourceHost.paintContents
        let scene = CompiledScene()
        var tx = Transaction(contextId: compositorContextId)
        for id in UInt64(3)...128 {
            var update = LayerPropertyUpdate(nodeId: id)
            update.clip = RenderClip(
                rect: (0, 0, 8, 6), radii: (1, 1, 1, 1), antiAlias: true, transform: .identity)
            tx.propertyUpdates.append(update)
        }
        tx.linkChanges = [
            PropertyLinkChange(
                layer: 3, property: .width,
                link: .init(inputs: [.cycle(.init(period: 1_000_000_000))], expression: .input()))
        ]
        tx.detached = [LayerDetached(nodeId: 4)]
        tx.inserted = [LayerInserted(nodeId: 4, parentId: 3, index: 0)]
        try store.ingest(tx).get()
        let base = try #require(store.publish())
        let sample = try #require(base.samplingAnimations(at: 250_000_000))
        scene.update(base, paints: paints)
        let held = scene.view
        #expect(scene.update(sample, paints: paints) == 1)
        func clip(_ view: CompiledView) -> RoundedClip? {
            guard let layer = view.tree.get(3) else { return nil }
            return layerClipRect(layer.model.properties, layer.effectiveBounds(), .identity)
        }
        #expect(clip(held) != clip(scene.view))
        #expect(scene.view.tree.layers.detachedStorage(from: held.tree.layers)?.records == 15)

        var drop = Transaction(contextId: compositorContextId)
        drop.removed = [LayerRemoved(nodeId: 3)]
        try store.ingest(drop).get()
        _ = store.publish()
        let after = try #require(store.publish())
        #expect(scene.update(after, paints: paints) <= 15)
        #expect(scene.view.tree.get(4) == nil && clip(scene.view) == nil)
        #expect(held.tree.get(4)?.parent == 3 && clip(held) != nil)
        #expect(scene.update(sample, paints: paints) <= 15)
        #expect(scene.view.tree.get(4)?.parent == 3 && clip(scene.view) != clip(held))
    }

    @Test func repeatedPaintWritesCompileFromTheReadersOwnBase() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        let paints = store.resourceHost.paintContents
        let handles = (1...3).map {
            paints.register([.init(kind: .image, imageHandle: UInt64($0))], width: 1, height: 1)
        }
        var setup = Transaction(contextId: compositorContextId)
        setup.created = [.init(nodeId: 1, kind: .container, initialContent: .paint(handles[0]))]
        try store.ingest(setup).get()
        let initial = try #require(store.publish())
        let fast = CompiledScene()
        let slow = CompiledScene()
        for compiler in [fast, slow] { compiler.update(initial, paints: paints) }
        func write(_ indices: [Int]) throws {
            var edit = Transaction(contextId: compositorContextId)
            edit.paintReplacements = indices.map { .init(nodeId: 1, paint: handles[$0]) }
            try store.ingest(edit).get()
        }
        try write([1, 0])
        try write([2])
        let middle = try #require(store.publish())
        fast.update(middle, paints: paints)
        #expect(fast.paintLookups == 0)
        #expect(fast.affected(by: [.evict(handle: 3)]) == [1])
        try write([0, 1])
        let latest = try #require(store.publish())
        for compiler in [fast, slow] {
            compiler.update(latest, paints: paints)
            #expect(compiler.affected(by: [.evict(handle: 2)]) == [1])
            #expect(compiler.affected(by: [.evict(handle: 1), .evict(handle: 3)]).isEmpty)
        }
        #expect(fast.paintLookups == 0)
        slow.update(initial, paints: paints)
        #expect(slow.affected(by: [.evict(handle: 1)]) == [1])
    }

    @Test func sharedPaintAndReplacement() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        let paints = store.resourceHost.paintContents
        let handle = paints.register(
            [
                .init(kind: .image, imageHandle: 41),
                .init(kind: .textLayout, textLayoutHandle: 12),
            ], width: 8, height: 8)
        let scene = CompiledScene()
        try populate(store, count: 4)
        var edit = Transaction(contextId: compositorContextId)
        for id: UInt64 in [3, 4] {
            var update = LayerPropertyUpdate(nodeId: id)
            update.content = .paint(handle)
            edit.propertyUpdates.append(update)
        }
        try store.ingest(edit).get()
        scene.update(store.publish()!, paints: paints)
        let replacement = ImageStoreMutation.replace(
            handle: 41, source: .init(content: .encoded(bytes: [1])))
        #expect(scene.affected(by: [replacement]) == [3, 4])
        #expect(scene.paintLookups == 0)
        var remove = Transaction(contextId: compositorContextId)
        remove.removed = [LayerRemoved(nodeId: 3)]
        try store.ingest(remove).get()
        scene.update(store.publish()!, paints: paints)
        #expect(scene.affected(by: [replacement]) == [4])
        remove.removed = [LayerRemoved(nodeId: 4)]
        try store.ingest(remove).get()
        scene.update(store.publish()!, paints: paints)
        #expect(scene.affected(by: [replacement]).isEmpty)
    }

    @Test func materialAndClipChangeWithoutMovingChildren() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try populate(store, count: 1000)
        let scene = CompiledScene()
        let paints = store.resourceHost.paintContents
        scene.update(store.publish()!, paints: paints)
        for role in [BackdropMaterialRole.sidebar, .menu] {
            var tx = Transaction(contextId: compositorContextId)
            var update = LayerPropertyUpdate(nodeId: 1)
            update.backdropAttachment = BackdropAttachment(
                materialRole: role,
                blendingMode: .behindWindow, state: .active, appearance: .auto, emphasized: false,
                mask: .none, shape: .rect((0, 0, 8, 6)))
            update.clip = RenderClip(
                rect: (0, 0, 5, 4), radii: (1, 1, 1, 1),
                antiAlias: true, transform: .identity)
            tx.propertyUpdates = [update]
            try store.ingest(tx).get()
            let snapshot = store.publish()!
            #expect(scene.update(snapshot, paints: paints) == 1)
            #expect(scene.view.tree.get(1)?.backdropAttachment?.materialRole == role)
            #expect(scene.view.tree.get(1)?.model.properties.clip == update.clip)
        }
    }

    /// Styled layers that move, fade and change places plan what a fresh walk
    /// does, whether the scene followed every publication, missed some, or
    /// starts at one that describes only a change.
    @Test func styledLayersReplayAgainstAFreshWalk() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        let paints = store.resourceHost.paintContents
        let scene = CompiledScene()
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 64, height: 64),
                pixelSize: .init(width: 96, height: 96), fractionalScale: 1.5))
        var layers = Transaction(contextId: compositorContextId)
        for id in UInt64(1)...12 {
            layers.created.append(
                PresentationWalkTests.layer(id, x: Float(id * 2), y: Float(id), w: 22, h: 20))
            layers.inserted.append(
                LayerInserted(nodeId: id, parentId: id == 1 ? 0 : 1, index: .max))
            var style = LayerPropertyUpdate(nodeId: id)
            style.backgroundColor = Color(r: Float(id) / 12, g: 0.5, b: 0.4, a: 0.7)
            style.cornerRadii = (2, 4, 3, 1)
            layers.propertyUpdates.append(style)
        }
        try store.ingest(layers).get()
        var shown: [[LayerAppearance: DrawnAppearance]] = []
        var seed: UInt64 = 123
        for step in 0..<48 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let id = 2 + (seed >> 20) % 11
            var edit = Transaction(contextId: compositorContextId)
            var change = LayerPropertyUpdate(nodeId: step.isMultiple(of: 4) ? 1 : id)
            change.opacity = Float(seed % 8 + 1) / 8
            change.position = Point2D(x: Float(seed % 21) + 0.25, y: Float(step % 17))
            edit.propertyUpdates = [change]
            if step.isMultiple(of: 3) {
                edit.detached = [LayerDetached(nodeId: id)]
                edit.inserted = [LayerInserted(nodeId: id, parentId: 1, index: 0)]
            }
            try store.ingest(edit).get()
            let snapshot = try #require(store.publish())
            if step % 5 == 1 { continue }
            scene.update(snapshot, paints: paints)
            let late = CompiledScene()
            late.update(snapshot, paints: paints)
            let frame = FrameInfo(outputId: 1)
            let expected = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, target: target, frame: frame)
            #expect(expected.drawn.count == 12)
            for replayed in [scene, late] {
                let plan = replayed.view.buildFramePlan(target: target, frame: frame)
                #expect(plan.drawn == expected.drawn, "step \(step)")
                #expect(plan.ops.count == expected.ops.count, "step \(step)")
            }
            #expect(!shown.contains(expected.drawn), "step \(step) changed nothing")
            shown.append(expected.drawn)
        }
    }

    @Test func replayAgainstFreshWalk() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try populate(store, count: 100)
        let scene = CompiledScene()
        scene.update(store.publish()!, paints: store.resourceHost.paintContents)
        var seed: UInt64 = 0xED17
        var previous: [LayerAppearance: DrawnAppearance]?
        for i in 0..<128 {
            seed = seed &* 6364136223846793005 &+ 1
            let id = 3 + seed % 98
            var tx = Transaction(contextId: compositorContextId)
            var update = LayerPropertyUpdate(nodeId: i % 4 == 0 ? 1 : id)
            switch i % 8 {
            case 0: update.scrollOffset = Point2D(x: Float(i % 7), y: 1)
            case 1:
                tx.detached = [LayerDetached(nodeId: id)]
                tx.inserted = [LayerInserted(nodeId: id, parentId: 1 + (seed >> 32) % 2, index: 0)]
            case 2: update.opacity = Float(i % 9) / 9
            case 3: update.content = .external(ClientSurfaceID(raw: UInt32(seed % 20 + 1)))
            case 4: update.position = Point2D(x: Float(i % 5), y: 2.75)
            case 5: update.transform = .scale(1.25, 0.75, 1)
            case 6:
                update.bounds = Bounds(w: Float(i % 11), h: 3.5)
                update.clip = RenderClip(
                    rect: (0, 0, 5, 4), radii: (1, 1, 1, 1),
                    antiAlias: true, transform: .identity)
            default: update.resizing = .scalesToFill
            }
            tx.propertyUpdates = [update]
            try store.ingest(tx).get()
            let snapshot = store.publish()!
            if i % 7 == 0 { continue }
            scene.update(snapshot, paints: store.resourceHost.paintContents)
            let scale = i.isMultiple(of: 2) ? 1.25 : 2.0
            let target = RenderTargetAssembly.make(
                .init(
                    outputId: 1, logicalRect: .init(width: 64, height: 64),
                    pixelSize: .init(width: UInt32(64 * scale), height: UInt32(64 * scale)),
                    fractionalScale: scale))
            let frame = FrameInfo(outputId: 1)
            let a = scene.view.buildFramePlan(damage: snapshot.damage, target: target, frame: frame)
            let b = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, damage: snapshot.damage,
                target: target, frame: frame)
            #expect(a.drawn == b.drawn)
            #expect(a.clientDraws == b.clientDraws)
            #expect(a.resourceSummary.textureReferences == b.resourceSummary.textureReferences)
            #expect(a.ops.count == b.ops.count)
            for (left, right) in zip(a.ops, b.ops) {
                guard case .textureQuad(let x) = left, case .textureQuad(let y) = right else {
                    Issue.record("Expected external texture")
                    return
                }
                #expect(
                    x.layerId == y.layerId && x.dst == y.dst && x.src == y.src && x.alpha == y.alpha
                )
            }
            let actual = a.damage(since: previous, preservesContents: true)
            let expected = b.damage(since: previous, preservesContents: true)
            #expect(
                actual.full == expected.full && actual.repair == expected.repair
                    && actual.presented == expected.presented)
            previous = b.drawn
        }
    }
}
