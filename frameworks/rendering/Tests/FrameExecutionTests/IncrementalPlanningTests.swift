import NucleusGraphics
import RenderModel
import Testing

@testable import FrameExecution
@testable import FramePlanning

@MainActor
@Suite struct IncrementalPlanningTests {
    private let target = RenderTargetAssembly.make(
        .init(
            outputId: 1, logicalRect: .init(width: 512, height: 512),
            pixelSize: .init(width: 512, height: 512), fractionalScale: 1))

    private func make(_ count: Int, painted: Bool = false) throws -> RetainedTreeStore {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var batch = Transaction(contextId: compositorContextId)
        // One moving piece between two large groups at the same depth.
        for index in 0...count {
            let id = UInt64(index + 1)
            let x = index == count / 2 ? 4 : 128 + index % 128
            var layer = LayerCreated(
                nodeId: id, kind: .container,
                position: .init(x: Float(x), y: Float(index / 128)),
                anchorPoint: .init(), bounds: .init(w: 1, h: 1))
            if painted {
                let handle = store.resourceHost.paintContents.register(
                    [PaintCommand(kind: .rect, x: 0, y: 0, w: 1, h: 1)], width: 1, height: 1)
                layer.initialContent = .paint(handle)
            } else {
                layer.visualStyle = VisualStyle(backgroundColor: Color(1, 0, 0, 0.75))
            }
            batch.created.append(layer)
            batch.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
        }
        try store.ingest(batch).get()
        return store
    }

    private func draft(
        _ snapshot: RenderSnapshot, store: RetainedTreeStore, compiler: CompiledScene,
        history: CompositionHistory
    ) -> FrameDraft {
        compiler.update(snapshot, paints: store.resourceHost.paintContents)
        return FrameDraft(
            .init(
                snapshot: snapshot, damage: snapshot.damage, target: target,
                frame: .init(outputId: 1, width: 512, height: 512), history: history),
            scene: compiler.view, content: store.resourceHost)
    }

    @Test(arguments: [128, 4096], [false, true])
    func moveAmongStationarySiblings(_ count: Int, painted: Bool) throws {
        let store = try make(count, painted: painted)
        let compiler = CompiledScene()
        var history = CompositionHistory()
        let initial = try #require(store.publish())
        let base = draft(initial, store: store, compiler: compiler, history: history)
        history.drawing = .init(base.plan)
        history.isIntact = true
        history.format = .init(width: 512, height: 512, range: .standard)
        let id = UInt64(count / 2 + 1)
        var edit = Transaction(contextId: compositorContextId)
        var move = LayerPropertyUpdate(nodeId: id)
        move.position = .init(x: 10, y: 10)
        edit.propertyUpdates = [move]
        try store.ingest(edit).get()
        let snapshot = try #require(store.publish())
        let next = draft(snapshot, store: store, compiler: compiler, history: history)
        let plan = next.plan
        #expect(plan.reused)
        #expect(plan.work.visited == 1 && plan.work.lowered == 1)
        #expect(plan.work.copied <= 16 && plan.work.coverageChecks == 1)
        #expect(next.repair.damage.compared == 2)
        #expect(next.content.resourceLookups == 0)
        if painted {
            #expect(next.content.paints[PaintContentHandle(raw: id)] != nil)
            #expect(next.content.paints[PaintContentHandle(raw: UInt64(count + 1))] != nil)
        }
        #expect(next.repair.composition.candidates <= 16)
        print(
            "siblings=\(count) painted=\(painted) \(plan.work) lookups=\(next.content.resourceLookups) "
                + "compare=\(next.repair.damage.compared) candidates=\(next.repair.composition.candidates)"
        )
        #expect(next.repair.composition.drawnOperationCount == 1)
        #expect(next.repair.damage.repair.pixelCount == 2)
        let fresh = PresentationWalk.buildFramePlan(
            tree: snapshot.tree, damage: snapshot.damage,
            target: target, frame: plan.frame)
        #expect(plan.drawn == fresh.drawn)
        #expect(plan.resourceSummary.textureReferences == fresh.resourceSummary.textureReferences)
        #expect(base.plan.drawn != fresh.drawn)
        let prefix = try #require(fresh.stationaryPrefix(since: base.plan.drawn))
        #expect(plan.stationaryPrefix(from: base.plan, candidates: prefix.end) == nil)
        #expect(plan.stationaryPrefix(from: base.plan, candidates: prefix.end + 1) == prefix)
    }

    @Test(arguments: [false, true])
    func onlyAnUnbrokenChainCanBridgeSkippedFrames(_ skip: Bool) throws {
        let store = try make(128)
        let compiler = CompiledScene()
        let initial = try #require(store.publish())
        let first = draft(initial, store: store, compiler: compiler, history: .init())
        var history = CompositionHistory()
        history.drawing = .init(first.plan)
        var snapshot = initial
        for id: UInt64 in [65, 2, 111] {
            var edit = Transaction(contextId: compositorContextId)
            var update = LayerPropertyUpdate(nodeId: id)
            update.position = .init(x: Float(id), y: 10)
            edit.propertyUpdates = [update]
            try store.ingest(edit).get()
            snapshot = try #require(store.publish())
            if !skip || id != 2 { compiler.adopt(snapshot) }
        }
        let next = draft(snapshot, store: store, compiler: compiler, history: history)
        let fresh = PresentationWalk.buildFramePlan(
            tree: snapshot.tree, damage: snapshot.damage, target: target, frame: next.plan.frame)
        #expect(next.plan.reused == !skip)
        if !skip { #expect(next.plan.work.visited == 3) }
        #expect(next.plan.drawn == fresh.drawn)
    }

    @Test func sparseRebindingAcrossEveryLeafSharesGeometry() throws {
        let store = try make(1919, painted: true)
        // One unrelated solid outside this output must not disable the
        // index for the other 1,920 appearances.
        var outside = Transaction(contextId: compositorContextId)
        outside.created = [
            LayerCreated(
                nodeId: 1921, kind: .container, position: .init(x: 50_000, y: 0),
                anchorPoint: .init(), bounds: .init(w: 1, h: 1),
                visualStyle: VisualStyle(backgroundColor: Color(1, 0, 0, 1)))
        ]
        outside.inserted = [.init(nodeId: 1921, parentId: 0, index: .max)]
        try store.ingest(outside).get()
        let compiler = CompiledScene()
        let initial = try #require(store.publish())
        let first = draft(initial, store: store, compiler: compiler, history: .init())
        try #require(first.plan.reusable && first.plan.ops.count == 1920)
        var history = CompositionHistory()
        history.drawing = .init(first.plan)
        history.isIntact = true
        history.format = .init(width: 512, height: 512, range: .standard)
        let held = compiler.view
        var edit = Transaction(contextId: compositorContextId)
        for id in stride(from: 1, through: 1920, by: 16) {
            edit.paintReplacements.append(.init(nodeId: UInt64(id), paint: .init(raw: 2)))
        }
        try store.ingest(edit).get()
        let snapshot = try #require(store.publish())
        let next = draft(snapshot, store: store, compiler: compiler, history: history)
        let fresh = PresentationWalk.buildFramePlan(
            tree: snapshot.tree, damage: snapshot.damage, target: target, frame: next.plan.frame)
        #expect(next.plan.reused)
        #expect(next.plan.work.copied == 0)
        #expect(next.plan.work.rebound == 120)
        let repair = next.repair.damage.repair
        let fullWalk = FrameComposition(
            fresh, output: next.plan.bounds, repair: repair, paints: next.content.paints)
        #expect(next.repair.composition.passes == fullWalk.passes)
        #expect(next.repair.composition.candidates <= 150)
        #expect(compiler.view.records.detachedStorage(from: held.records)?.records == 0)
        #expect(next.plan.work.visited == 0 && next.plan.work.lowered == 0)
        #expect(snapshot.tree.layers.detachedStorage(from: initial.tree.layers)?.records == 0)
        #expect(next.plan.ops.bindings.changes(from: snapshot.tree.layers.bindings).isEmpty)
        #expect(next.plan.ops.bindings.changes(from: first.plan.ops.bindings) == snapshot.changed)
        #expect(next.plan.drawn == fresh.drawn)
        #expect(
            next.plan.resourceSummary.textureReferences == fresh.resourceSummary.textureReferences)
        #expect(next.plan.resourceSummary.paintRequests.first?.layerID == 1)
        #expect(first.plan.resourceSummary.textureReferences.count == 1920)
        for index in stride(from: 0, to: 1920, by: 16) {
            guard case .textureQuad(let old) = first.plan.ops[index],
                case .textureQuad(let bound) = next.plan.ops[index]
            else { Issue.record("Missing texture"); return }
            #expect(old.texture?.raw == UInt64(index + 1))
            #expect(bound.texture?.raw == 2)
        }
    }

    @Test(arguments: [false, true])
    func movingParentIncludesReboundDescendant(moveChild: Bool) throws {
        let store = try make(3, painted: true)
        var attach = Transaction(contextId: compositorContextId)
        attach.inserted = [
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
            LayerInserted(nodeId: 3, parentId: 1, index: 1),
        ]
        try store.ingest(attach).get()
        let compiler = CompiledScene()
        let first = draft(
            try #require(store.publish()), store: store, compiler: compiler, history: .init())
        var history = CompositionHistory()
        history.drawing = .init(first.plan)
        history.format = .init(width: 512, height: 512, range: .standard)
        history.isIntact = true
        var edit = Transaction(contextId: compositorContextId)
        var move = LayerPropertyUpdate(nodeId: 1)
        move.position = .init(x: 12, y: 24)
        edit.propertyUpdates = [move]
        if moveChild {
            var child = LayerPropertyUpdate(nodeId: 2)
            child.position = .init(x: 8, y: 6)
            edit.propertyUpdates.append(child)
        }
        edit.paintReplacements = [.init(nodeId: 2, paint: .init(raw: 3))]
        try store.ingest(edit).get()
        let snapshot = try #require(store.publish())
        let next = draft(snapshot, store: store, compiler: compiler, history: history)
        let fresh = PresentationWalk.buildFramePlan(
            tree: snapshot.tree, damage: snapshot.damage, target: target, frame: next.plan.frame)
        let expected = fresh.damage(since: first.plan.drawn, preservesContents: true)
        #expect(next.plan.reused && next.plan.work.visited == 3)
        #expect(next.plan.work.rebound == 0)
        #expect(next.plan.drawn == fresh.drawn)
        #expect(next.repair.damage.repair == expected.repair)
    }

    @Test func damageAndBindingsSurviveMixedAndSkippedEdits() throws {
        let store = try make(31, painted: true)
        let compiler = CompiledScene()
        let initial = try #require(store.publish())
        let first = draft(initial, store: store, compiler: compiler, history: .init())
        var history = CompositionHistory()
        history.drawing = .init(first.plan)
        history.format = .init(width: 512, height: 512, range: .standard)
        history.isIntact = true

        func compare(_ snapshot: RenderSnapshot) -> FramePlan {
            let next = draft(snapshot, store: store, compiler: compiler, history: history)
            let fresh = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, damage: snapshot.damage, target: target, frame: next.plan.frame
            )
            let damage = fresh.damage(since: history.layers, preservesContents: true)
            #expect(next.plan.drawn == fresh.drawn)
            #expect(next.repair.damage.repair == damage.repair)
            #expect(
                next.plan.resourceSummary.textureReferences
                    == fresh.resourceSummary.textureReferences)
            history.drawing = .init(next.plan)
            return next.plan
        }

        var change = Transaction(contextId: compositorContextId)
        change.paintReplacements = [
            .init(nodeId: 1, paint: .init(raw: 2)),
            .init(nodeId: 2, paint: .init(raw: 3), damage: [.init(w: 1, h: 1)]),
            .init(nodeId: 3, paint: .init(raw: 4)),
        ]
        try store.ingest(change).get()
        var move = Transaction(contextId: compositorContextId)
        var update = LayerPropertyUpdate(nodeId: 3)
        update.position = .init(x: 48, y: 32)
        move.propertyUpdates = [update]
        try store.ingest(move).get()
        let mixed = try #require(store.publish())
        #expect(mixed.damage[3]?.bindingOnly == false)
        let patched = compare(mixed)
        #expect(patched.work.rebound == 1 && patched.work.visited == 2)
        #expect(patched.drawing(.init(layer: 1))?.content == .all)

        change.paintReplacements = [.init(nodeId: 1, paint: .init(raw: 5))]
        try store.ingest(change).get()
        let skipped = try #require(store.publish())
        change.paintReplacements = [.init(nodeId: 17, paint: .init(raw: 6))]
        try store.ingest(change).get()
        let latest = try #require(store.publish())
        #expect(latest.tree.layers.detachedIDs(from: mixed.tree.layers) == [1, 17])
        #expect(latest.tree.layers.detachedIDs(from: skipped.tree.layers) == [17])
        #expect(!compare(latest).reused)
        #expect(first.plan.resourceSummary.textureReferences.count == 32)
    }

    @Test func localPaintHistoryExpiresWithoutEditingGeometry() throws {
        let store = try make(31, painted: true)
        let compiler = CompiledScene()
        var history = CompositionHistory()
        let initial = try #require(store.publish())
        history.drawing = .init(
            draft(initial, store: store, compiler: compiler, history: history).plan)
        history.format = .init(width: 512, height: 512, range: .standard)
        history.isIntact = true
        let rect = RenderRect(w: 0.5, h: 0.5)
        var edit = Transaction(contextId: compositorContextId)
        edit.paintReplacements = [.init(nodeId: 1, paint: .init(raw: 2), damage: [rect])]
        try store.ingest(edit).get()
        let partial = draft(
            try #require(store.publish()), store: store, compiler: compiler, history: history)
        let local = PaintDamage(rect: rect, paintings: [.init(raw: 1)])
        #expect(partial.plan.resourceSummary.paintRequests.first?.localDamage == local)
        history.drawing = .init(partial.plan)
        edit.paintReplacements = [.init(nodeId: 1, paint: .init(raw: 3))]
        try store.ingest(edit).get()
        let snapshot = try #require(store.publish())
        let full = draft(snapshot, store: store, compiler: compiler, history: history)
        #expect(full.plan.reused && full.plan.work.rebound == 1)
        #expect(full.plan.work.visited == 0 && full.plan.work.copied == 0)
        #expect(full.plan.resourceSummary.paintDamage.isEmpty)
        #expect(full.plan.resourceSummary.paintRequests.first?.localDamage == nil)
        #expect(partial.plan.resourceSummary.paintRequests.first?.localDamage == local)
        let fresh = PresentationWalk.buildFramePlan(
            tree: snapshot.tree, damage: snapshot.damage, target: target, frame: full.plan.frame)
        let expected = fresh.damage(since: partial.plan.drawn, preservesContents: true)
        #expect(full.repair.damage.repair == expected.repair)
    }

    @Test func replacementPreservesOldPaintsAndSharingKeepsThePlan() throws {
        let store = try make(128, painted: true)
        let compiler = CompiledScene()
        let initial = try #require(store.publish())
        let first = draft(initial, store: store, compiler: compiler, history: .init())
        let old = PaintContentHandle(raw: 65)
        let paints = store.resourceHost.paintContents
        let other = SwiftResourceHost()
        #expect(compiler.view.paintings(for: first.plan, from: other.paintContents) == nil)
        let subset = compiler.view.plan(
            for: initial, previous: nil, damage: [:], target: target,
            frame: first.plan.frame, rootContexts: [compositorContextId],
            rootLayerIDs: [65], lockContexts: nil, retain: true, sampleTime: nil)
        let visible = try #require(compiler.view.paintings(for: subset, from: paints))
        #expect(subset.reusable && visible.count == 1)
        #expect(visible[old] != nil && visible[.init(raw: 1)] == nil)
        func replace(_ handle: PaintContentHandle, after prior: FramePlan) throws -> FrameDraft {
            var edit = Transaction(contextId: compositorContextId)
            edit.paintReplacements = [.init(nodeId: 65, paint: handle)]
            try store.ingest(edit).get()
            let snapshot = try #require(store.publish())
            var history = CompositionHistory()
            history.drawing = .init(prior)
            let next = draft(snapshot, store: store, compiler: compiler, history: history)
            let fresh = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, damage: snapshot.damage, target: target, frame: next.plan.frame
            )
            let summary = next.plan.resourceSummary
            #expect(summary.textureReferences == fresh.resourceSummary.textureReferences)
            #expect(
                summary.paintRequests.map(\.reference)
                    == fresh.resourceSummary.paintRequests.map(\.reference))
            #expect(next.plan.drawn == fresh.drawn)
            #expect(
                next.plan.stationaryPrefix(from: prior, candidates: next.plan.ops.count)
                    == fresh.stationaryPrefix(since: prior.drawn))
            return next
        }
        let new = paints.register(
            [PaintCommand(kind: .roundedRect, x: 0, y: 0, w: 1, h: 1)], width: 1, height: 1)
        let next = try replace(new, after: first.plan)
        #expect(next.plan.reused && next.content.resourceLookups == 0)
        #expect(next.content.paints[old] == nil && next.content.paints[new] != nil)
        let shared = try replace(.init(raw: 1), after: next.plan)
        #expect(shared.plan.reused && shared.plan.resourceSummary.paintRequests.count == 128)
        #expect(shared.content.resourceLookups == 0)
        #expect(shared.content.paints[new] == nil)
        let split = try replace(new, after: shared.plan)
        #expect(compiler.paintLookups == 0)
        #expect(split.plan.reused && split.plan.resourceSummary.paintRequests.count == 129)
        #expect(split.content.resourceLookups == 0)
        #expect(first.content.paints[old] != nil && first.content.paints[new] == nil)
        #expect(first.plan.resourceSummary.textureReferences[64].handle.raw == old.raw)
    }

    @Test func paintAndMovementFollowPlacementAcrossPages() throws {
        let store = try make(32, painted: true)
        var reorder = Transaction(contextId: compositorContextId)
        reorder.inserted = [LayerInserted(nodeId: 2, parentId: 0, index: .max)]
        try store.ingest(reorder).get()
        let compiler = CompiledScene()
        let first = draft(
            try #require(store.publish()), store: store, compiler: compiler, history: .init())
        let before = first.plan.drawn
        let last = LayerAppearance(layer: 2)
        #expect(before[last]?.order == 32)
        var history = CompositionHistory()
        history.drawing = .init(first.plan)
        history.format = .init(width: 512, height: 512, range: .standard)
        history.isIntact = true
        for (moving, painted) in [(UInt64(17), UInt64(2)), (2, 17)] {
            var batch = Transaction(contextId: compositorContextId)
            var update = LayerPropertyUpdate(nodeId: moving)
            update.position = .init(x: Float(moving), y: 40)
            batch.propertyUpdates = [update]
            batch.paintReplacements = [.init(nodeId: painted, paint: .init(raw: 1))]
            try store.ingest(batch).get()
            let snapshot = try #require(store.publish())
            let next = draft(snapshot, store: store, compiler: compiler, history: history)
            let fresh = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, damage: snapshot.damage, target: target, frame: next.plan.frame
            )
            #expect(next.plan.reused && next.plan.work.rebound == 1)
            #expect(next.plan.drawn == fresh.drawn)
            #expect(next.plan.drawn[LayerAppearance(layer: painted)]?.content == .all)
            let expected = fresh.damage(since: history.layers, preservesContents: true)
            #expect(next.repair.damage.repair == expected.repair)
            history.drawing = .init(next.plan)
        }
        #expect(first.plan.drawn == before)
    }

    @Test(arguments: [12, 128, 4096])
    func scrollEditsMeasureEachTouchedPageOnce(_ count: Int) throws {
        let store = try make(count)
        let compiler = CompiledScene()
        let base = draft(
            try #require(store.publish()), store: store, compiler: compiler, history: .init())
        let before = base.plan.drawn
        var history = CompositionHistory()
        history.drawing = .init(base.plan)
        history.format = .init(width: 512, height: 512, range: .standard)
        history.isIntact = true
        var batch = Transaction(contextId: compositorContextId)
        // The first and last pages straddle branches for the largest plan.
        for id in [count, 3, count - 1, 1, 2, count - 2] {
            var update = LayerPropertyUpdate(nodeId: UInt64(id))
            update.position = .init(x: Float(id % 32 + 16), y: 40)
            batch.propertyUpdates.append(update)
        }
        try store.ingest(batch).get()
        let snapshot = try #require(store.publish())
        let next = draft(snapshot, store: store, compiler: compiler, history: history)
        #expect(next.plan.reused && next.plan.work.coverageChecks == 6)
        #expect(next.plan.work.copied == min(count + 1, 32))
        let fresh = PresentationWalk.buildFramePlan(
            tree: snapshot.tree, damage: snapshot.damage, target: target, frame: next.plan.frame)
        #expect(next.plan.drawn == fresh.drawn)
        #expect(base.plan.drawn == before)
        let damage = fresh.damage(since: before, preservesContents: true)
        #expect(next.repair.damage.repair == damage.repair)
        let reference = FrameComposition(
            fresh, output: fresh.bounds, repair: damage.repair)
        #expect(next.repair.composition.passes == reference.passes)
    }

    /// Each patch uses the last accepted order and a current scene.
    /// Keep the first plan live while a sequence edits different pages.
    @Test func editsAcrossPagesMatchFreshPlansAndRepairs() throws {
        let store = try make(256)
        let compiler = CompiledScene()
        var history = CompositionHistory()
        let first = draft(
            try #require(store.publish()), store: store, compiler: compiler,
            history: history
        ).plan
        let baseline = first.drawn
        history.drawing = .init(first)
        history.format = .init(width: 512, height: 512, range: .standard)
        history.isIntact = true
        for step in 1...50 {
            var change = Transaction(contextId: compositorContextId)
            var update = LayerPropertyUpdate(nodeId: UInt64(1 + (step * 17) % 257))
            update.position = .init(x: Float(step % 12 + 18), y: Float(step % 6))
            change.propertyUpdates = [update]
            try store.ingest(change).get()
            let sample = try #require(store.publish())
            let next = draft(sample, store: store, compiler: compiler, history: history)
            #expect(next.plan.reused)
            let fresh = PresentationWalk.buildFramePlan(
                tree: sample.tree, damage: sample.damage,
                target: target, frame: next.plan.frame)
            #expect(next.plan.drawn == fresh.drawn)
            let prior = try #require(history.previous)
            #expect(
                next.plan.stationaryPrefix(from: prior, candidates: next.plan.ops.count)
                    == fresh.stationaryPrefix(since: prior.drawn))
            #expect(
                next.plan.stationaryPrefix(from: first, candidates: next.plan.ops.count)
                    == fresh.stationaryPrefix(since: baseline))
            let expected = fresh.damage(since: history.layers, preservesContents: true)
            #expect(next.repair.damage.repair == expected.repair)
            let reference = FrameComposition(fresh, output: fresh.bounds, repair: expected.repair)
            #expect(next.repair.composition.passes == reference.passes)
            history.drawing = .init(next.plan)
        }
        #expect(first.drawn == baseline)
    }

    @Test func targetRootAndLockChangesReplaceHistory() throws {
        #expect(RetainedPlan.fits(appearances: 10_100, operations: 10_100, bindings: 10_100))
        #expect(!RetainedPlan.fits(appearances: .max, operations: 1, bindings: 1))
        #expect(!RetainedPlan.fits(appearances: 1, operations: .max, bindings: 1))
        #expect(!RetainedPlan.fits(appearances: 1, operations: 1, bindings: .max))
        let store = try make(32)
        let compiler = CompiledScene()
        let snapshot = try #require(store.publish())
        let first = draft(snapshot, store: store, compiler: compiler, history: .init()).plan
        func redraw(
            _ target: RenderTarget, roots: [UInt64]? = nil,
            lock: Set<ContextID>? = nil, retain: Bool = true
        ) -> FramePlan {
            compiler.view.plan(
                for: snapshot, previous: first, damage: [:], target: target,
                frame: FrameInfo(outputId: target.outputId), rootContexts: [compositorContextId],
                rootLayerIDs: roots, lockContexts: lock, retain: retain, sampleTime: nil)
        }
        let idle = redraw(target)
        #expect(idle.reused && idle.work.visited == 0)
        #expect(idle.frame.width == 512 && idle.frame.height == 512)
        #expect(idle.drawn.values.allSatisfy { $0.content == .none })
        let locked = redraw(target, lock: [])
        #expect(!locked.reusable && locked.ops.isEmpty && locked.drawn.isEmpty)
        let subset = redraw(target, roots: [2])
        #expect(!subset.reused && subset.ops.count == 1)
        let repeated = redraw(target, roots: [2, 1, 2, 2])
        #expect(!repeated.reusable)
        #expect(repeated.drawn.count == 4)
        #expect(repeated.drawn[LayerAppearance(layer: 2, index: 0)]?.order == 0)
        #expect(repeated.drawn[LayerAppearance(layer: 2, index: 1)]?.order == 2)
        #expect(repeated.drawn[LayerAppearance(layer: 2, index: 2)]?.order == 3)
        #expect(!redraw(target, retain: false).reusable)
        for output in [UInt64(1), 2] {
            let size: UInt32 = output == 1 ? 1024 : 512
            let other = RenderTargetAssembly.make(
                .init(
                    outputId: output, logicalRect: .init(width: 512, height: 512),
                    pixelSize: .init(width: size, height: size), fractionalScale: Double(size) / 512
                ))
            let changed = redraw(other)
            let fresh = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, target: other,
                frame: changed.frame)
            #expect(!changed.reused && changed.drawn == fresh.drawn)
        }
    }

    @Test func scrollingRecomputesDescendantsAndOcclusionForcesFullWalk() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        let compiler = CompiledScene()
        var batch = Transaction(contextId: compositorContextId)
        for id in UInt64(1)...3 {
            batch.created.append(
                LayerCreated(
                    nodeId: id, kind: .container,
                    position: .init(x: id == 1 ? 0 : 15, y: 5), anchorPoint: .init(),
                    bounds: .init(w: 48, h: 48),
                    visualStyle: VisualStyle(backgroundColor: Color(1, 0, 0, 0.5))))
            batch.inserted.append(LayerInserted(nodeId: id, parentId: id == 1 ? 0 : 1, index: .max))
        }
        var history = CompositionHistory()
        func apply(_ batch: Transaction) throws -> FramePlan {
            try store.ingest(batch).get()
            let snapshot = try #require(store.publish())
            let plan = draft(snapshot, store: store, compiler: compiler, history: history).plan
            let fresh = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, damage: snapshot.damage,
                target: target, frame: plan.frame)
            #expect(plan.drawn == fresh.drawn)
            #expect(plan.ops.count == fresh.ops.count)
            history.drawing = .init(plan)
            return plan
        }
        let first = try apply(batch)
        var scroll = LayerPropertyUpdate(nodeId: 1)
        scroll.scrollOffset = .init(x: 4, y: 2)
        var edit = Transaction(contextId: compositorContextId)
        edit.propertyUpdates = [scroll]
        let moved = try apply(edit)
        #expect(moved.reused && moved.work.visited == 3)
        #expect(moved.drawn != first.drawn)
        var top = LayerPropertyUpdate(nodeId: 3)
        top.visualStyle = .set(VisualStyle(backgroundColor: Color(1, 0, 0, 1)))
        edit.propertyUpdates = [top]
        let covered = try apply(edit)
        #expect(!covered.reusable && covered.ops.count == 2)
        top.position = .init(x: 80, y: 5)
        edit.propertyUpdates = [top]
        let exposed = try apply(edit)
        #expect(!exposed.reused && exposed.ops.count == 3)
        var reorder = Transaction(contextId: compositorContextId)
        reorder.detached = [LayerDetached(nodeId: 2)]
        reorder.inserted = [LayerInserted(nodeId: 2, parentId: 1, index: .max)]
        let reordered = try apply(reorder)
        #expect(!reordered.reused && reordered.drawn != exposed.drawn)
    }

    @Test func aPartialOutputKeepsOnlyItsOwnPaintsAcrossSharedAndHiddenEdits() throws {
        let store = try make(8, painted: true)
        let registry = store.resourceHost.paintContents
        let compiler = CompiledScene()
        let handles = (1...5).map { number in
            registry.register(
                [.init(kind: .image, imageHandle: UInt64(number))], width: 1, height: 1)
        }
        var previous: FramePlan?
        func update(_ replacements: [PaintContentHandle]) throws -> FramePaints {
            var tx = Transaction(contextId: compositorContextId)
            for (index, handle) in replacements.enumerated() {
                tx.paintReplacements.append(.init(nodeId: UInt64(index + 1), paint: handle))
            }
            try store.ingest(tx).get()
            let snapshot = try #require(store.publish())
            compiler.update(snapshot, paints: registry)
            let plan = compiler.view.plan(
                for: snapshot, previous: previous, damage: snapshot.damage, target: target,
                frame: .init(outputId: 1, width: 512, height: 512),
                rootContexts: [compositorContextId], rootLayerIDs: [1, 2],
                lockContexts: nil, retain: true, sampleTime: nil)
            #expect(previous == nil || plan.reused)
            previous = plan
            return try #require(compiler.view.paintings(for: plan, from: registry))
        }
        let held = try update([handles[0], handles[0], handles[1], handles[2], handles[3]])
        let split = try update([handles[1], handles[0], handles[4]])
        let joined = try update([handles[1], handles[1]])
        #expect(held.count == 1 && held[handles[1]] == nil)
        #expect(Set(held.dynamic.keys) == [handles[0]])
        #expect(split.count == 2 && Set(split.dynamic.keys) == [handles[0], handles[1]])
        #expect(joined.count == 1 && joined[handles[0]] == nil)
        #expect(joined.registration(for: handles[4]) == nil)
        #expect(Set(joined.dynamic.keys) == [handles[1]])
        #expect(compiler.paintLookups == 0)
    }

    @Test func anUnvisitedPaintCannotLeakIntoANearlyCompleteOutput() throws {
        let store = try make(32, painted: true)
        let compiler = CompiledScene()
        let registry = store.resourceHost.paintContents
        let outside = registry.register([.init(kind: .image, imageHandle: 9)], width: 1, height: 1)
        let roots = Array(UInt64(1)...32)
        var prior: FramePlan?
        for step in 0...2 {
            var tx = Transaction(contextId: compositorContextId)
            tx.paintReplacements = [
                .init(nodeId: 33, paint: outside),
                .init(nodeId: 1, paint: step == 1 ? outside : .init(raw: 2)),
            ]
            try store.ingest(tx).get()
            let sample = try #require(store.publish())
            compiler.update(sample, paints: registry)
            let plan = compiler.view.plan(
                for: sample, previous: prior, damage: sample.damage, target: target,
                frame: .init(outputId: 1), rootContexts: [compositorContextId],
                rootLayerIDs: roots, lockContexts: nil, retain: true, sampleTime: nil)
            let paints = try #require(compiler.view.paintings(for: plan, from: registry))
            #expect(plan.reused == (step > 0))
            #expect((paints[outside] != nil) == (step == 1))
            #expect((paints.dynamic[outside] != nil) == (step == 1))
            prior = plan
        }
    }

    @Test func sharedPaintsRemainScopedWhileTheVisibleFractionChanges() throws {
        let store = try make(63, painted: true)
        let registry = store.resourceHost.paintContents
        let compiler = CompiledScene()
        let handles = (1...17).map { image in
            registry.register(
                [.init(kind: .image, imageHandle: UInt64(image))], width: 1, height: 1)
        }
        var history = CompositionHistory()
        history.format = .init(width: 512, height: 512, range: .standard)
        var held: FramePaints?
        var last = 0
        // Change which side is smaller twice. Each original paint has
        // four users. Move some of the users without changing their names.
        for (step, hidden) in [0, 1, 16, 17, 32, 33, 48, 63, 64, 60, 32, 7, 0].enumerated() {
            var edit = Transaction(contextId: compositorContextId)
            if step == 0 {
                for i in 0..<64 {
                    edit.paintReplacements.append(
                        .init(nodeId: UInt64(i + 1), paint: handles[i / 4]))
                }
            } else {
                for i in min(last, hidden)..<max(last, hidden) {
                    var move = LayerPropertyUpdate(nodeId: UInt64(i + 1))
                    move.position = .init(x: i < hidden ? 600 : Float(i), y: 0)
                    edit.propertyUpdates.append(move)
                }
                // Both shared and exclusive names change behind the edge.
                edit.paintReplacements = [
                    .init(nodeId: 1, paint: handles[step.isMultiple(of: 2) ? 16 : 15]),
                    .init(nodeId: 64, paint: handles[step.isMultiple(of: 3) ? 16 : 15]),
                ]
            }
            try store.ingest(edit).get()
            let sample = try #require(store.publish())
            let next = draft(sample, store: store, compiler: compiler, history: history)
            let fresh = PresentationWalk.buildFramePlan(
                tree: sample.tree, damage: sample.damage, target: target, frame: next.plan.frame)
            let expected = Set(fresh.resourceSummary.paintRequests.map { $0.reference.handle.raw })
            let paints = next.content.paints
            #expect(next.plan.reused == (step > 0))
            #expect(next.plan.ops.count == 64 - hidden)
            if hidden == 17 || hidden == 7 {
                #expect(next.plan.retained?.membership?.excluded == true)
            } else if hidden == 60 {
                #expect(next.plan.retained?.membership?.excluded == false)
            }
            #expect(next.content.resourceLookups == 0)
            #expect(paints.count == expected.count)
            #expect(Set(paints.dynamic.keys.map(\.raw)) == expected)
            for handle in handles {
                #expect((paints[handle] != nil) == expected.contains(handle.raw))
            }
            if step == 2 { held = paints }
            history.drawing = .init(next.plan)
            history.isIntact = true
            last = hidden
        }
        let earlier = try #require(held)
        #expect(earlier.count == 12 && earlier[handles[16]] == nil)
        #expect(earlier[handles[4]] != nil)
    }

    @Test(arguments: [false, true])
    func offscreenChildReentersThroughParentWithItsLatestPaint(underGlass: Bool) throws {
        let store = try make(32, painted: true)
        let compiler = CompiledScene()
        var setup = Transaction(contextId: compositorContextId)
        setup.created = [
            .init(
                nodeId: 34, kind: .container, position: .init(x: 512, y: 10),
                anchorPoint: .init(), bounds: .init(w: 10, h: 10)),
            .init(
                nodeId: 35, kind: .container, position: .init(), anchorPoint: .init(),
                bounds: .init(w: 10, h: 10), initialContent: .paint(.init(raw: 1))),
        ]
        setup.inserted = [
            .init(nodeId: 34, parentId: 0, index: .max),
            .init(nodeId: 35, parentId: 34, index: 0),
        ]
        if underGlass {
            var glass = LayerCreated(
                nodeId: 36, kind: .container,
                position: .init(x: 480, y: 0), anchorPoint: .init(), bounds: .init(w: 32, h: 32))
            glass.backdropAttachment = BackdropAttachment(
                materialRole: .default, clearBlurSigma: 2, blendingMode: .withinWindow,
                state: .active, appearance: .auto, emphasized: false, mask: .none,
                shape: .rect((0, 0, 32, 32)))
            setup.created.append(glass)
            setup.inserted.append(.init(nodeId: 36, parentId: 0, index: .max))
        }
        try store.ingest(setup).get()
        var history = CompositionHistory()
        history.format = .init(width: 512, height: 512, range: .standard)
        for (step, x) in [512, 512, 511, 510, 512, 540, -10, -9, 12].enumerated() {
            if step > 0 {
                var edit = Transaction(contextId: compositorContextId)
                if step != 1 {
                    var move = LayerPropertyUpdate(nodeId: 34)
                    move.position = .init(x: Float(x), y: 10)
                    edit.propertyUpdates = [move]
                }
                edit.paintReplacements = [.init(nodeId: 35, paint: .init(raw: UInt64(step + 1)))]
                try store.ingest(edit).get()
            }
            let sample = try #require(store.publish())
            let next = draft(sample, store: store, compiler: compiler, history: history)
            let plan = next.plan
            try #require(plan.reusable && plan.reused == (step > 0), "step \(step)")
            let fresh = PresentationWalk.buildFramePlan(
                tree: sample.tree, damage: sample.damage, target: target, frame: plan.frame)
            #expect(plan.drawn == fresh.drawn)
            let visible = x > -10 && x < 512
            #expect(plan.ops.count == (visible ? 34 : 33) + (underGlass ? 1 : 0))
            #expect(
                plan.resourceSummary.textureReferences == fresh.resourceSummary.textureReferences)
            let expected = fresh.damage(since: history.layers, preservesContents: history.isIntact)
            #expect(next.repair.damage.repair == expected.repair)
            #expect(next.repair.damage.presented == expected.presented)
            let full = FrameComposition(
                fresh, output: plan.bounds, repair: expected.repair, paints: next.content.paints)
            #expect(next.repair.composition.passes == full.passes)
            let acquired = next.repair.composition.repairing(
                nil, of: plan, paints: next.content.paints)
            let complete = FrameComposition(
                fresh, output: plan.bounds, repair: nil, paints: next.content.paints)
            #expect(acquired.passes == complete.passes)
            #expect(acquired.paintings.map(\.reference) == complete.paintings.map(\.reference))
            if step == 1 {
                // A different target can see the child without an edit.
                let wide = RenderTargetAssembly.make(
                    .init(
                        outputId: 1, logicalRect: .init(width: 1024, height: 512),
                        pixelSize: .init(width: 1024, height: 512), fractionalScale: 1))
                let changed = compiler.view.plan(
                    for: sample, previous: plan, damage: [:], target: wide,
                    frame: FrameInfo(outputId: 1), rootContexts: [compositorContextId],
                    rootLayerIDs: nil, lockContexts: nil, retain: true, sampleTime: nil)
                let reference = PresentationWalk.buildFramePlan(
                    tree: sample.tree, target: wide, frame: changed.frame)
                #expect(!changed.reused && changed.ops.count == plan.ops.count + 1)
                #expect(changed.drawn == reference.drawn)
            }
            history.drawing = .init(plan)
            history.isIntact = true
        }
    }

    @Test func clippedPaintsLeaveAndReturnWithoutMovingOtherPages() throws {
        let store = try make(4096, painted: true)
        let compiler = CompiledScene()
        var history = CompositionHistory()
        let original = draft(
            try #require(store.publish()), store: store, compiler: compiler, history: history
        ).plan
        let initial = original.drawn
        let resources = original.resourceSummary.textureReferences
        history.drawing = .init(original)
        history.isIntact = true
        history.format = .init(width: 512, height: 512, range: .standard)
        // Empty the first leaf completely and change the lengths of two
        // other leaves with nonconsecutive edits. Then reverse each step.
        let ids = [UInt64(4097), 17] + Array(UInt64(1)...16)
        for hidden in [true, false, true, false] {
            var batch = Transaction(contextId: compositorContextId)
            for id in ids {
                var edit = LayerPropertyUpdate(nodeId: id)
                edit.clip = .some(
                    hidden
                        ? RenderClip(
                            rect: (2, 2, 1, 1), radii: (0, 0, 0, 0), antiAlias: false,
                            transform: .identity) : nil)
                batch.propertyUpdates.append(edit)
            }
            try store.ingest(batch).get()
            let snapshot = try #require(store.publish())
            let next = draft(snapshot, store: store, compiler: compiler, history: history)
            let plan = next.plan
            #expect(plan.reused && plan.work.visited == ids.count)
            #expect(plan.work.copied == 33)
            #expect(plan.ops.count == 4097 - (hidden ? ids.count : 0))
            #expect(next.content.resourceLookups == 0)
            #expect(next.content.paints.count == plan.ops.count)
            #expect((next.content.paints[.init(raw: 1)] == nil) == hidden)
            let fresh = PresentationWalk.buildFramePlan(
                tree: snapshot.tree, damage: snapshot.damage, target: target, frame: plan.frame)
            #expect(plan.drawn == fresh.drawn)
            #expect(
                plan.resourceSummary.textureReferences == fresh.resourceSummary.textureReferences)
            #expect(
                plan.resourceSummary.paintRequests.map(\.layerID)
                    == fresh.resourceSummary.paintRequests.map(\.layerID))
            let expected = fresh.damage(since: history.layers, preservesContents: true)
            #expect(next.repair.damage.repair == expected.repair)
            #expect(next.repair.damage.presented == expected.presented)
            #expect(
                original.drawn == initial && original.resourceSummary.textureReferences == resources
            )
            history.drawing = .init(plan)
        }
    }

    @Test func movingGlassRebuildsReadsAndRepairAcrossCommandPages() throws {
        let store = try make(128)
        let compiler = CompiledScene()
        var batch = Transaction(contextId: compositorContextId)
        var glass = LayerCreated(
            nodeId: 130, kind: .container,
            position: .init(x: 4, y: 0), anchorPoint: .init(), bounds: .init(w: 32, h: 32))
        glass.backdropAttachment = BackdropAttachment(
            materialRole: .default, clearBlurSigma: 2, blendingMode: .behindWindow,
            state: .active, appearance: .auto, emphasized: false, mask: .none,
            shape: .rect((0, 0, 32, 32)))
        batch.created = [glass]
        batch.inserted = [LayerInserted(nodeId: 130, parentId: 0, index: .max)]
        try store.ingest(batch).get()
        var history = CompositionHistory()
        let first = draft(
            try #require(store.publish()), store: store, compiler: compiler,
            history: history)
        #expect(first.plan.reusable && first.plan.resourceSummary.backdrops.count == 1)
        history.drawing = .init(first.plan)
        history.isIntact = true
        history.format = .init(width: 512, height: 512, range: .standard)
        let moves: [(UInt64, Float)] = [(130, 122), (1, 140), (130, 4), (65, 18)]
        for (id, x) in moves {
            var edit = Transaction(contextId: compositorContextId)
            var update = LayerPropertyUpdate(nodeId: id)
            update.position = .init(x: x, y: 1)
            edit.propertyUpdates = [update]
            try store.ingest(edit).get()
            let sample = try #require(store.publish())
            let next = draft(sample, store: store, compiler: compiler, history: history)
            #expect(next.plan.reused == (id != 130))
            let fresh = PresentationWalk.buildFramePlan(
                tree: sample.tree, damage: sample.damage,
                target: target, frame: next.plan.frame)
            let reference = fresh.damage(since: history.layers, preservesContents: true)
            #expect(next.plan.drawn == fresh.drawn)
            #expect(next.repair.damage.repair == reference.repair)
            #expect(next.repair.damage.presented == reference.presented)
            let expected = FrameComposition(fresh, output: fresh.bounds, repair: reference.repair)
            #expect(next.repair.composition.passes == expected.passes)
            history.drawing = .init(next.plan)
        }
    }

    @Test func rejectedOrSkippedChangesAndNewBindingsNeverBorrowWrongOrder() throws {
        let store = try make(32)
        let compiler = CompiledScene()
        let accepted = draft(
            try #require(store.publish()), store: store, compiler: compiler,
            history: .init()
        ).plan
        let bench = try FrameBench()
        let output = bench.content.compositions
        output.submitted(.init(accepted), filtered: .init(), to: 1)
        output.accept(1)
        func edited(_ x: Float) throws -> FrameDraft {
            var batch = Transaction(contextId: compositorContextId)
            var move = LayerPropertyUpdate(nodeId: 17)
            move.position = .init(x: x, y: 5)
            batch.propertyUpdates = [move]
            try store.ingest(batch).get()
            return draft(
                try #require(store.publish()), store: store, compiler: compiler,
                history: output.history(of: 1))
        }
        let rejected = try edited(7)
        #expect(rejected.plan.reused)
        output.submitted(.init(rejected.plan), filtered: .init(), to: 1)
        output.refuse(1)
        #expect(output.history(of: 1).layers == accepted.drawn)
        let next = try edited(9)
        #expect(!next.plan.reused && next.repair.damage.full)
        #expect(next.plan.drawn != rejected.plan.drawn)
        output.submitted(.init(next.plan), filtered: .init(), to: 1)
        output.accept(1)
        let history = output.history(of: 1)
        var removal = Transaction(contextId: compositorContextId)
        removal.removed = [LayerRemoved(nodeId: 17)]
        try store.ingest(removal).get()
        let removed = draft(
            try #require(store.publish()), store: store, compiler: compiler,
            history: history)
        #expect(!removed.plan.reused && removed.plan.ops.count == 32)
        let replacement = try make(32)
        let other = draft(
            try #require(replacement.publish()), store: replacement,
            compiler: compiler, history: history)
        #expect(!other.plan.reused && other.plan.drawn == accepted.drawn)
        output.forget(1)
        #expect(output.history(of: 1).previous == nil)
    }
}
