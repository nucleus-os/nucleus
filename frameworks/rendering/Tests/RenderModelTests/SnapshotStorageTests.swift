import BitmeadowGraphics
import Testing

@testable import RenderModel

@MainActor
@Suite struct SnapshotStorageTests {
    private func populated(_ count: Int, limits: SnapshotLimits) throws -> RetainedTreeStore {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost(), limits: limits)
        var setup = Transaction(contextId: compositorContextId)
        for id in UInt64(1)...UInt64(count) {
            setup.created.append(LayerCreated(nodeId: id, kind: .container))
            setup.inserted.append(LayerInserted(nodeId: id, parentId: id == 1 ? 0 : 1, index: .max))
        }
        try store.ingest(setup).get()
        return store
    }

    @Test func placementSharesStablePagesAndSurvivesMixedEdits() throws {
        let store = try populated(33, limits: SnapshotLimits())
        let original = try #require(store.publish())
        func move(_ x: Float) throws -> RenderSnapshot {
            var edit = Transaction(contextId: compositorContextId)
            edit.placements = (2...33).map {
                LayerPlacement(
                    nodeId: UInt64($0), frame: RenderRect(x: x, y: 2, w: x, h: 10),
                    clipped: x == 20)
            }
            try store.ingest(edit).get()
            return try #require(store.publish())
        }
        let first = try move(20)
        let second = try move(30)
        let layers = second.tree.layers
        #expect(layers.detachedStorage(from: original.tree.layers)?.records == 0)
        #expect(layers.detachedIDs(from: original.tree.layers).isSuperset(of: 2...33))
        #expect(original.tree.get(2)?.model.properties.clip == nil)
        #expect(first.tree.get(2)?.model.properties.clip?.rect.2 == 20)
        #expect(second.tree.get(2)?.model.properties.clip?.rect.2 == 30)
        var edit = Transaction(contextId: compositorContextId)
        var update = LayerPropertyUpdate(nodeId: 2)
        update.opacity = 0.5
        edit.propertyUpdates = [update]
        edit.removed = [LayerRemoved(nodeId: 3)]
        try store.ingest(edit).get()
        let last = store.snapshot()
        #expect(last.get(2)?.model.properties.opacity == 0.5)
        #expect(last.get(2)?.model.properties.position.x == 30)
        #expect(last.get(3) == nil)
        #expect(first.tree.get(3)?.model.properties.position.x == 20)
    }

    @Test func paintJournalRejectsAtomicallyAndPinsOnlyLiveRevisions() throws {
        let store = try populated(3, limits: SnapshotLimits())
        let paints = store.resourceHost.paintContents
        func register(_ width: Float) -> PaintContentHandle {
            paints.register([PaintCommand(kind: .rect, w: width, h: 1)], width: 8, height: 8)
        }
        let old = register(1)
        let next = register(2)
        var setup = Transaction(contextId: compositorContextId)
        var initial = LayerPropertyUpdate(nodeId: 2)
        initial.content = .paint(old)
        setup.propertyUpdates = [initial]
        try store.ingest(setup).get()
        var held = store.publish()
        let revision = store.revision
        let area = RenderRect(x: 0, y: 0, w: 2, h: 1)
        var replace = Transaction(contextId: compositorContextId)
        replace.paintReplacements = [.init(nodeId: 2, paint: next, damage: [area])]
        for id: UInt64 in [2, 3, 99] {
            var bad = replace
            bad.paintReplacements.append(.init(nodeId: id, paint: id == 2 ? .none : old))
            #expect(throws: TransactionApplier.ApplyError.self) { try store.ingest(bad).get() }
        }
        var conflict = replace
        conflict.propertyUpdates = [initial]
        #expect(throws: TransactionApplier.ApplyError.self) { try store.ingest(conflict).get() }
        var removal = replace
        removal.removed = [LayerRemoved(nodeId: 1)]
        #expect(throws: TransactionApplier.ApplyError.self) { try store.ingest(removal).get() }
        #expect(store.revision == revision)
        #expect(store.snapshot().layers.changed.isEmpty)
        #expect(store.snapshot().get(2)?.content == .paint(old))

        try store.ingest(replace).get()
        var latest = store.publish()
        paints.release(old)
        paints.release(next)
        #expect(paints.count == 2)
        #expect(latest?.changed == [2])
        #expect(latest?.damage[2]?.bindingOnly == true)
        #expect(latest?.damage[2]?.paintings == [old])
        #expect(latest?.damage[2]?.localContentRects == [area])
        #expect(held?.tree.get(2)?.content == .paint(old))
        let retainedNames = try #require(held?.tree.layers.bindings)
        held = nil
        while store.reclaimSnapshots() > 0 {}
        #expect(paints.content(old) == nil)
        #expect(paints.content(next) != nil)
        #expect(latest?.tree.get(2)?.content == .paint(next))
        latest = nil
        while store.reclaimSnapshots() > 0 {}
        #expect(paints.count == 0)
        #expect(store.snapshotUsage.bytes == 0)
        #expect(retainedNames[2] == .paint(old))
    }

    @Test func scatteredReplacementsAllocateOnlyPagesAndRetireOutOfOrder() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost(), limits: .init(batch: 1))
        let paints = store.resourceHost.paintContents
        let a = paints.register([PaintCommand(kind: .rect, w: 1, h: 1)], width: 1, height: 1)
        let b = paints.register([PaintCommand(kind: .rect, w: 2, h: 1)], width: 2, height: 1)
        var setup = Transaction(contextId: compositorContextId)
        let targets = Set(stride(from: UInt64(16), through: 1920, by: 16))
        for id in UInt64(1)...1920 {
            setup.created.append(
                LayerCreated(
                    nodeId: id, kind: .container,
                    initialContent: .paint(targets.contains(id) ? a : b)))
        }
        try store.ingest(setup).get()
        var first = store.publish()
        try #require(first != nil)
        func replace(_ handle: PaintContentHandle) throws -> RenderSnapshot? {
            var edit = Transaction(contextId: compositorContextId)
            edit.paintReplacements = targets.map { .init(nodeId: $0, paint: handle) }
            try store.ingest(edit).get()
            let before = store.snapshotUsage
            let snapshot = try #require(store.publish())
            let after = store.snapshotUsage
            #expect(after.allocations - before.allocations == after.pages - before.pages)
            #expect(snapshot.changed == targets && snapshot.damage.count == targets.count)
            return snapshot
        }
        var middle = try replace(b)
        var latest = try replace(a)
        let names = try #require(first?.tree.layers.bindings)
        #expect(middle?.tree.layers.bindings.changes(from: names) == targets)
        #expect(latest?.tree.layers.bindings.changes(from: names).isEmpty == true)
        paints.release(a)
        paints.release(b)
        middle = nil
        first = nil
        while store.reclaimSnapshots() > 0 {}
        #expect(paints.count == 2)
        #expect(latest?.tree.get(16)?.content == .paint(a))
        latest = nil
        while store.reclaimSnapshots() > 0 {}
        #expect(names[16] == .paint(a))
        #expect(paints.count == 0 && store.snapshotUsage.bytes == 0)
    }

    @Test func shiftedSlotsAndOutOfOrderReturnsKeepOnlyTheRequiredPins() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost(), limits: .init(batch: 1))
        let host = store.resourceHost
        let paints = host.paintContents
        let a = paints.register([PaintCommand(kind: .rect, w: 1, h: 1)], width: 1, height: 1)
        let b = paints.register([PaintCommand(kind: .rect, w: 2, h: 1)], width: 2, height: 1)
        let c = paints.register([PaintCommand(kind: .rect, w: 3, h: 1)], width: 3, height: 1)
        let texture = host.snapshots.reserve()
        let retired = RetiredTextures()
        host.snapshots.fill(
            texture, with: .init(raw: 87), size: .init(w: 1, h: 1), retiringInto: retired)
        var setup = Transaction(contextId: compositorContextId)
        setup.created = [
            .init(nodeId: 1, kind: .container, initialContent: .paint(a)),
            .init(nodeId: 2, kind: .container, initialContent: .snapshot(texture)),
            .init(nodeId: 3, kind: .container, initialContent: .paint(b)),
            .init(nodeId: 4, kind: .container, initialContent: .paint(a)),
        ]
        try store.ingest(setup).get()
        var first = store.publish()
        var shift = Transaction(contextId: compositorContextId)
        shift.removed = [.init(nodeId: 1)]
        shift.paintReplacements = [.init(nodeId: 4, paint: c)]
        try store.ingest(shift).get()
        var middle = store.publish()
        var last = Transaction(contextId: compositorContextId)
        last.removed = [.init(nodeId: 2)]
        last.paintReplacements = [.init(nodeId: 4, paint: b)]
        try store.ingest(last).get()
        var newest = store.publish()
        for handle in [a, b, c] { paints.release(handle) }
        host.snapshots.release(texture)
        #expect(newest?.tree.get(4)?.content == .paint(b))
        newest = nil
        while store.reclaimSnapshots() > 0 {}
        #expect(paints.count == 3 && retired.take().isEmpty)
        #expect(middle?.tree.get(4)?.content == .paint(c))
        middle = nil
        while store.reclaimSnapshots() > 0 {}
        #expect(paints.content(c) == nil && paints.count == 2)
        #expect(first?.tree.get(4)?.content == .paint(a))
        #expect(retired.take().isEmpty)
        first = nil
        while store.reclaimSnapshots() > 0 {}
        #expect(retired.take() == [TextureHandle(raw: 87)])
        #expect(paints.count == 0 && store.snapshotUsage.bytes == 0)
    }

    @Test func anotherActorReturnsTheLastLeaseWithoutReleasingPaint() async throws {
        actor Reader {
            var frame: RenderSnapshot?
            func display(_ next: RenderSnapshot?) { frame = next }
        }
        let reader = Reader()
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost(), limits: .init(batch: 1))
        let paints = store.resourceHost.paintContents
        let paint = paints.register([PaintCommand(kind: .rect, w: 1, h: 1)], width: 1, height: 1)
        var setup = Transaction(contextId: compositorContextId)
        setup.created = [LayerCreated(nodeId: 1, kind: .container, initialContent: .paint(paint))]
        try store.ingest(setup).get()
        await reader.display(store.publish())
        paints.release(paint)
        #expect(store.reclaimSnapshots() == 0)
        await reader.display(nil)
        #expect(paints.count == 1)
        #expect(store.snapshotUsage.revisions == 1)
        #expect(store.reclaimSnapshots() == 1)
        while store.snapshotUsage.pending > 0 {
            try #require(store.reclaimSnapshots() == 1)
        }
        #expect(paints.count == 0 && store.snapshotUsage.bytes == 0)
    }

    /// Every reader has room for a revision of its own.
    @Test func moreReadersHoldMoreRevisions() throws {
        let store = try populated(4, limits: SnapshotLimits(revisions: 2))
        func publish(_ opacity: Float) throws -> RenderSnapshot? {
            var edit = Transaction(contextId: compositorContextId)
            var value = LayerPropertyUpdate(nodeId: 2)
            value.opacity = opacity
            edit.propertyUpdates = [value]
            try store.ingest(edit).get()
            return store.publish()
        }
        store.readers = 3
        var held = try (1...4).map { try publish(Float($0) / 8) }
        #expect(held.allSatisfy { $0 != nil })
        #expect(try publish(0.75) == nil)
        held[0] = nil
        #expect(store.canPublish())
        // One that leaves takes its room with it.
        store.readers = 1
        #expect(!store.canPublish())
    }

    @Test func aStalledReaderPreservesLatestEditsAndDamage() throws {
        let store = try populated(32, limits: SnapshotLimits(revisions: 1))
        var held = store.publish()
        try #require(held != nil)
        let base = held?.revision
        for i in 1...256 {
            var edit = Transaction(contextId: compositorContextId)
            var value = LayerPropertyUpdate(nodeId: 2)
            value.opacity = Float(i) / 512
            value.content = .external(ClientSurfaceID(raw: UInt32(i)))
            edit.propertyUpdates = [value]
            try store.ingest(edit).get()
            #expect(store.publish() == nil)
        }
        var remove = Transaction(contextId: compositorContextId)
        remove.removed = [LayerRemoved(nodeId: 3)]
        try store.ingest(remove).get()
        #expect(!store.canPublish())
        #expect(store.publish() == nil)
        #expect(store.snapshotUsage.revisions == 1)
        #expect(held?.tree.get(2)?.effectiveOpacity() == 1)
        #expect(store.presentDirty)
        held = nil
        #expect(store.canPublish())
        #expect(store.canPublish())
        let latest = try #require(store.publish())
        #expect(latest.baseRevision == base)
        #expect(latest.changed == [1, 2, 3])
        #expect(latest.tree.get(2)?.effectiveOpacity() == 0.5)
        #expect(latest.tree.get(3) == nil)
        #expect(latest.damage[2]?.flags.content == true)
    }

    @Test func deepReparentKeepsTheWideReadersOrder() throws {
        let store = try populated(2048, limits: SnapshotLimits())
        var setup = Transaction(contextId: compositorContextId)
        for id in UInt64(2049)...2560 {
            setup.created.append(LayerCreated(nodeId: id, kind: .container))
            setup.inserted.append(
                LayerInserted(nodeId: id, parentId: id == 2049 ? 2 : id - 1, index: 0))
        }
        try store.ingest(setup).get()
        let first = try #require(store.publish())
        let before = store.snapshotUsage.pages
        var edit = Transaction(contextId: compositorContextId)
        edit.inserted = [LayerInserted(nodeId: 2048, parentId: 2560, index: 0)]
        try store.ingest(edit).get()
        let next = try #require(store.publish())
        #expect(next.changed == [1, 2048, 2560])
        #expect(next.tree.get(2560)?.children == [2048])
        #expect(first.tree.get(2560)?.children.isEmpty == true)
        #expect(first.tree.get(1)?.children[2046] == 2048)
        #expect(next.tree.get(1)?.children.count == 2046)
        // Three radix paths and two local child-order paths.
        #expect(store.snapshotUsage.pages - before < 64)
    }

    @Test func sharesPagesAndReclaimsInBoundedSteps() throws {
        let store = try populated(2048, limits: SnapshotLimits(batch: 2))
        var held = [try #require(store.publish())]
        let single = store.snapshotUsage
        held.append(try #require(store.publish()))
        #expect(store.snapshotUsage.pages == single.pages)
        #expect(store.snapshotUsage.allocations == single.allocations)
        var edit = Transaction(contextId: compositorContextId)
        var value = LayerPropertyUpdate(nodeId: 2)
        value.opacity = 0.5
        edit.propertyUpdates = [value]
        try store.ingest(edit).get()
        held.append(try #require(store.publish()))
        #expect(store.snapshotUsage.pages - single.pages <= 16)
        #expect(held[0].tree.get(2)?.effectiveOpacity() == 1)
        held.removeAll()
        #expect(store.reclaimSnapshots() == 2)
        #expect(store.snapshotUsage.pending > 0)
        while store.snapshotUsage.pending > 0 {
            let steps = store.reclaimSnapshots()
            try #require((1...2).contains(steps))
        }
        #expect(store.snapshotUsage.bytes == 0)
        #expect(store.snapshotUsage.pages == 0)
    }

    /// However much of a scene each revision replaces, the next one waits for
    /// a reader and never for the pages of those before it, which are let go
    /// of as fast as new ones come.
    @Test func whatIsLeftToReclaimHoldsNoRevisionBack() throws {
        let host = SwiftResourceHost()
        let store = RetainedTreeStore(resourceHost: host, limits: SnapshotLimits(batch: 4))
        let count: UInt64 = 600
        func paint(_ step: UInt64) throws {
            var edit = Transaction(contextId: compositorContextId)
            for id in 1...count {
                let paint = host.paintContents.register(
                    [PaintCommand(kind: .rect, w: Float(step), h: Float(id))], width: 4, height: 4)
                if step == 0 {
                    edit.created.append(
                        LayerCreated(nodeId: id, kind: .container, initialContent: .paint(paint)))
                } else {
                    var update = LayerPropertyUpdate(nodeId: id)
                    update.content = .paint(paint)
                    edit.propertyUpdates.append(update)
                }
                host.paintContents.release(paint)
            }
            try store.ingest(edit).get()
        }
        try paint(0)
        var held = try #require(store.publish())
        let whole = store.snapshotUsage.bytes
        var most: UInt64 = 0
        for step in 1...40 {
            try paint(UInt64(step))
            held = try #require(store.publish())
            #expect(held.changed.count == Int(count))
            most = max(most, store.snapshotUsage.bytes)
        }
        #expect(most < 5 * whole)
    }

    @Test func deviceLossInvalidatesTextureWithoutRevivingClientContent() throws {
        let host = SwiftResourceHost()
        let store = RetainedTreeStore(resourceHost: host)
        let retired = RetiredTextures()
        let texture = TextureHandle(raw: 83)
        let handle = host.snapshots.reserve()
        var setup = Transaction(contextId: compositorContextId)
        setup.created = [
            LayerCreated(nodeId: 1, kind: .container, initialContent: .snapshot(handle)),
            LayerCreated(
                nodeId: 2, kind: .container, initialContent: .external(ClientSurfaceID(raw: 7))),
        ]
        try store.ingest(setup).get()
        var held = store.publish()
        // The publication holds the name its layer shows, so the picture that
        // arrives after its creator let go still reaches the frame.
        host.snapshots.release(handle)
        host.snapshots.fill(
            handle, with: texture, size: Bounds(w: 20, h: 10), retiringInto: retired)
        #expect(host.snapshots.resolve(handle, in: retired)?.texture == texture)
        #expect(store.snapshotUsage.restorationBytes == 0)
        host.snapshots.releaseAll()
        #expect(host.snapshots.resolve(handle, in: retired) == nil)
        #expect(held?.tree.get(1)?.content == .snapshot(handle))
        held = nil
        while store.reclaimSnapshots() > 0 {}
        #expect(retired.take() == [texture])
    }

    @Test func bytePressureWakesOnlyAfterReturningCredit() async throws {
        let store = try populated(64, limits: SnapshotLimits(bytes: 1, batch: 4))
        var held = store.publish()
        try #require(held != nil)
        #expect(store.snapshotUsage.bytes > 1)
        await confirmation("the blocked producer wakes once") { wake in
            store.publicationWake = { wake() }
            #expect(store.publish() == nil)
            #expect(store.publish() == nil)
            held = nil
            store.publicationWake = nil
        }
        while store.reclaimSnapshots() > 0 {}
        #expect(store.snapshotUsage.bytes == 0)
        #expect(store.publish() != nil)
    }

    @Test func immutablePaintAndImageSourcesSurviveReplacementAndRelease() throws {
        let host = SwiftResourceHost()
        let store = RetainedTreeStore(resourceHost: host)
        let a = ImageSource(content: .encoded(bytes: [1, 2, 3]))
        let b = ImageSource(content: .encoded(bytes: [4, 5, 6]))
        let image = host.images.register(a)
        let commands = Array(
            repeating: PaintCommand(kind: .image, w: 4, h: 4, imageHandle: image), count: 128)
        let handle = host.paintContents.register(commands, width: 4, height: 4)
        var setup = Transaction(contextId: compositorContextId)
        for id in UInt64(1)...32 {
            setup.created.append(
                LayerCreated(nodeId: id, kind: .container, initialContent: .paint(handle)))
        }
        try store.ingest(setup).get()
        var held = [try #require(store.publish())]
        let baseline = store.snapshotUsage.restorationBytes
        #expect(baseline > UInt64(commands.count * MemoryLayout<PaintCommand>.stride))
        held.append(try #require(store.publish()))
        #expect(store.snapshotUsage.restorationBytes == baseline)
        #expect(host.images.replace(image, with: b))
        held.append(try #require(store.publish()))
        host.images.release(image)
        host.paintContents.release(handle)
        #expect(held[0].lease?.images[image] == a)
        #expect(held[2].lease?.images[image] == b)
        #expect(host.paintContents.content(handle)?.commands.count == 128)
        held.removeAll()
        while store.reclaimSnapshots() > 0 {}
        #expect(host.paintContents.count == 0)
        #expect(store.snapshotUsage.restorationBytes == 0)
    }
}
