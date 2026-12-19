import RenderModel
import Testing

@testable import FramePlanning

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
        #expect(scene.records[high] != nil)
        #expect(scene.update(first, paints: paints) <= 17)
        #expect(scene.records[high] == nil)
        let other = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try populate(other, count: 3)
        #expect(scene.update(other.publish()!, paints: other.resourceHost.paintContents) == 3)
        #expect(scene.records.count == 3)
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
        #expect(scene.affected(by: .text(12)) == [3, 4])
        #expect(scene.affected(by: .rasterScale) == [3, 4])
        var remove = Transaction(contextId: compositorContextId)
        remove.removed = [LayerRemoved(nodeId: 3)]
        try store.ingest(remove).get()
        scene.update(store.publish()!, paints: paints)
        #expect(scene.affected(by: [replacement]) == [4])
        remove.removed = [LayerRemoved(nodeId: 4)]
        try store.ingest(remove).get()
        scene.update(store.publish()!, paints: paints)
        #expect(scene.affected(by: [replacement]).isEmpty)
        #expect(scene.affected(by: .text(12)).isEmpty)
        #expect(scene.affected(by: .rasterScale).isEmpty)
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
            #expect(scene.affected(by: .material(role)) == [1])
            #expect(scene.clips.count == 1)
        }
        #expect(scene.affected(by: .material(.sidebar)).isEmpty)
    }

    @Test func replayAgainstFreshWalk() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try populate(store, count: 100)
        let scene = CompiledScene()
        scene.update(store.publish()!, paints: store.resourceHost.paintContents)
        var seed: UInt64 = 0xED17
        var previous: [LayerAppearance: LayerFrameSnapshot]?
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
            let a = scene.buildFramePlan(damage: snapshot.damage, target: target, frame: frame)
            let b = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, damage: snapshot.damage,
                target: target, frame: frame)
            #expect(a.layerSnapshots == b.layerSnapshots)
            #expect(a.contributions == b.contributions)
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
            let actual = a.prepareDamage(previous: previous, preservesContents: true)
            let expected = b.prepareDamage(previous: previous, preservesContents: true)
            #expect(
                actual.full == expected.full && actual.bounds == expected.bounds
                    && actual.rects.count == expected.rects.count
                    && actual.rects.allSatisfy(expected.rects.contains))
            previous = b.layerSnapshots
        }
    }
}
