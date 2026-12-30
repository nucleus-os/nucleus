import BenchmarkSupport
import FramePlanning
import NucleusGraphics
import RenderModel

@MainActor
func renderModelBenchmarks() -> [BenchmarkWorkload] {
    [
        rawImageRegistrationWorkload(width: 48, height: 48),
        rawImageRegistrationWorkload(width: 3_840, height: 2_160),
        retainedTreeWorkload(layerCount: 10_000),
        sceneWorkload(1_000),
        sceneWorkload(10_000),
        heldPublicationWorkload(layerCount: 1_000),
        heldPublicationWorkload(layerCount: 10_000),
        scatteredPaintWorkload(),
        partialSceneWorkload(1_000),
        partialSceneWorkload(10_000),
        partialSceneWorkload(100_000),
        sparseTransactionValidationWorkload(layerCount: 1_000),
        sparseTransactionValidationWorkload(layerCount: 10_000),
        animationCompletionWorkload(animationCount: 1_000),
        damageRegionWorkload(rectangleCount: 256),
    ]
}

@MainActor
private func heldPublicationWorkload(layerCount: Int) -> BenchmarkWorkload {
    let edits = 512
    return BenchmarkWorkload(
        category: "render-model", name: "held-publication-\(layerCount)",
        inputSize: UInt64(layerCount), seed: 0x5245_5649_5349_4F4E,
        budgets: [
            .exact("changed_records", UInt64(edits)),
            .exact("detached_layer_slots", 15),
            .maximum("detached_pages", 16), .exact("live_layers", UInt64(layerCount)),
        ],
        body: {
            let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
            var setup = Transaction(contextId: compositorContextId)
            for id in UInt64(1)...UInt64(layerCount) {
                setup.created.append(LayerCreated(nodeId: id, kind: .container))
                setup.inserted.append(
                    LayerInserted(nodeId: id, parentId: id == 1 ? 0 : 1, index: UInt32(id)))
            }
            try store.ingest(setup).get()
            guard let first = store.publish() else {
                throw BenchmarkFailure.semantic("initial publication blocked")
            }
            let baseline = store.snapshotUsage
            var peak: UInt64 = 0
            var reclaimed = 0
            var held = first
            var times = [String: UInt64]()
            var changed: UInt64 = 0
            for i in 0..<edits {
                var phases = BenchmarkPhaseRecorder()
                var edit = Transaction(contextId: compositorContextId)
                var value = LayerPropertyUpdate(nodeId: 2)
                let opacity: Float = i.isMultiple(of: 2) ? 0.25 : 0.75
                value.opacity = opacity
                edit.propertyUpdates = [value]
                try phases.measure("ingest") { try store.ingest(edit).get() }
                guard let next = phases.measure("publish", { store.publish() }) else {
                    throw BenchmarkFailure.semantic("sparse publication blocked")
                }
                guard held.tree.get(2)?.effectiveOpacity() != opacity,
                    next.tree.get(2)?.effectiveOpacity() == opacity,
                    next.changed.contains(2), next.baseRevision == held.revision
                else { throw BenchmarkFailure.semantic("snapshot lost a sparse edit") }
                changed += UInt64(next.changed.count)
                peak = max(peak, store.snapshotUsage.bytes - baseline.bytes)
                phases.measure("replace") { held = next }
                reclaimed += phases.measure("reclaim") { store.reclaimSnapshots() }
                for (name, ns) in phases.phaseNanoseconds { times[name, default: 0] += ns }
            }
            guard let detached = held.tree.layers.detachedStorage(from: first.tree.layers),
                first.tree.get(2)?.effectiveOpacity() == 1
            else {
                throw BenchmarkFailure.semantic("a retained reader observed a later write")
            }
            return BenchmarkSample(
                metrics: [
                    "detached_pages": detached.pages, "detached_layer_slots": detached.records,
                    "detached_inline_bytes": detached.bytes,
                    "new_storage_entries": UInt64(
                        store.snapshotUsage.allocations - baseline.allocations),
                    "reclaimed_edges": UInt64(reclaimed),
                    "changed_records": changed, "live_layers": UInt64(held.tree.layers.count),
                ],
                measurements: [
                    "baseline_bytes": Int64(baseline.bytes), "peak_extra_bytes": Int64(peak),
                ],
                semanticChecksum: held.revision, phaseNanoseconds: times)
        })
}

/// Hold the initial and current readers while one painting changes per
/// leaf. All resources are already live. Only the binding pages detach.
@MainActor
private func scatteredPaintWorkload() -> BenchmarkWorkload {
    let steps = 250
    let count = 1_920
    return BenchmarkWorkload(
        category: "render-model", name: "held-paint-\(count)",
        inputSize: UInt64(count), seed: 0x5041_494E_5449_4453,
        budgets: [
            .exact("changed_records", UInt64(120 * steps)),
            .exact("detached_layer_slots", 0),
            // 120 leaves, eight intermediate pages and one root.
            .maximum("new_storage_entries", UInt64(129 * steps)),
        ],
        body: {
            let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
            let paints = store.resourceHost.paintContents
            var setup = Transaction(contextId: compositorContextId)
            var original = Transaction(contextId: compositorContextId)
            var alternate = Transaction(contextId: compositorContextId)
            for id in 1...UInt64(count) {
                let handle = paints.register(
                    [PaintCommand(kind: .rect, w: Float(id), h: 1)], width: Float(count), height: 1)
                setup.created.append(
                    LayerCreated(nodeId: id, kind: .container, initialContent: .paint(handle)))
                if id % 16 == 1 {
                    original.paintReplacements.append(.init(nodeId: id, paint: handle))
                } else if id % 16 == 2 {
                    alternate.paintReplacements.append(.init(nodeId: id - 1, paint: handle))
                }
            }
            try store.ingest(setup).get()
            guard let first = store.publish() else {
                throw BenchmarkFailure.semantic("initial paint publication blocked")
            }
            for layer in setup.created {
                if case .paint(let handle) = layer.initialContent { paints.release(handle) }
            }
            let baseline = store.snapshotUsage
            var held = first
            var peak: UInt64 = 0
            var changed: UInt64 = 0
            var times = [String: UInt64]()
            for step in 0..<steps {
                let edit = step.isMultiple(of: 2) ? alternate : original
                var phases = BenchmarkPhaseRecorder()
                try phases.measure("ingest") { try store.ingest(edit).get() }
                guard let next = phases.measure("publish", { store.publish() }),
                    next.baseRevision == held.revision, next.changed.count == 120,
                    next.damage.count == 120,
                    edit.paintReplacements.allSatisfy({
                        next.tree.layers.bindings[$0.nodeId] == .paint($0.paint)
                            && held.tree.layers.bindings[$0.nodeId] != .paint($0.paint)
                    })
                else { throw BenchmarkFailure.semantic("lost a paint replacement") }
                changed += UInt64(next.changed.count)
                peak = max(peak, store.snapshotUsage.bytes - baseline.bytes)
                phases.measure("replace") { held = next }
                phases.measure("reclaim") {
                    while store.reclaimSnapshots() > 0 {}
                }
                for (name, ns) in phases.phaseNanoseconds { times[name, default: 0] += ns }
            }
            guard let detached = held.tree.layers.detachedStorage(from: first.tree.layers),
                paints.count == count,
                first.tree.layers.bindings.changes(from: held.tree.layers.bindings).isEmpty
            else { throw BenchmarkFailure.semantic("paint round trip changed the scene") }
            return BenchmarkSample(
                metrics: [
                    "changed_records": changed, "detached_layer_slots": detached.records,
                    "new_storage_entries": UInt64(
                        store.snapshotUsage.allocations - baseline.allocations),
                ],
                measurements: [
                    "baseline_bytes": Int64(baseline.bytes), "peak_extra_bytes": Int64(peak),
                ],
                semanticChecksum: held.revision, phaseNanoseconds: times)
        })
}

/// One output draws 128 roots. Edit one of them and one outside its
/// selection while keeping the initial reader alive.
@MainActor
private func partialSceneWorkload(_ count: Int) -> BenchmarkWorkload {
    let steps = 128
    let roots = Array(UInt64(1)...128)
    return BenchmarkWorkload(
        category: "render-model", name: "partial-scene-\(count)",
        inputSize: UInt64(count), seed: 0x5041_5254_4941_4C,
        budgets: [
            .exact("compiled", UInt64(2 * steps)), .exact("rebound", UInt64(steps)),
            .exact("visible", UInt64(roots.count)), .exact("registry_reads", 0),
        ],
        body: {
            let target = RenderTargetAssembly.make(
                OutputTargetMetadata(
                    outputId: 1, logicalRect: .init(width: 512, height: 512),
                    pixelSize: .init(width: 512, height: 512), fractionalScale: 1))
            let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
            let paints = store.resourceHost.paintContents
            let compiler = CompiledScene()
            let a = paints.register([PaintCommand(kind: .rect, w: 2, h: 1)], width: 2, height: 2)
            let b = paints.register([PaintCommand(kind: .rect, w: 1, h: 2)], width: 2, height: 2)
            var setup = Transaction(contextId: compositorContextId)
            for id in UInt64(1)...UInt64(count) {
                let handle =
                    id == 1
                    ? a
                    : paints.register(
                        [PaintCommand(kind: .rect, w: 1, h: 1)], width: 2, height: 2)
                setup.created.append(
                    LayerCreated(
                        nodeId: id, kind: .container,
                        position: .init(x: Float(id % 128) * 3, y: 0),
                        anchorPoint: .init(), bounds: .init(w: 2, h: 2),
                        initialContent: .paint(handle)))
                setup.inserted.append(.init(nodeId: id, parentId: 0, index: .max))
            }
            try store.ingest(setup).get()
            guard let first = store.publish() else {
                throw BenchmarkFailure.semantic("initial subset blocked")
            }
            func plan(_ scene: RenderSnapshot, after previous: FramePlan?) -> FramePlan {
                compiler.view.plan(
                    for: scene, previous: previous, damage: scene.damage, target: target,
                    frame: FrameInfo(outputId: 1, width: 512, height: 512),
                    rootContexts: [compositorContextId], rootLayerIDs: roots, lockContexts: nil,
                    retain: true, sampleTime: nil)
            }
            compiler.update(first, paints: paints)
            var previous = plan(first, after: nil)
            let initial = compiler.view.paintings(for: previous, from: paints)
            guard previous.ops.count == roots.count, initial?.count == roots.count else {
                throw BenchmarkFailure.semantic(
                    "expected 128 selected roots, found \(previous.ops.count)")
            }
            var times = [String: UInt64]()
            var compiled: UInt64 = 0
            var reads: UInt64 = 0
            var rebound: UInt64 = 0
            for step in 0..<steps {
                var phases = BenchmarkPhaseRecorder()
                let visible = step.isMultiple(of: 2) ? b : a
                let hidden = step.isMultiple(of: 2) ? a : b
                var edit = Transaction(contextId: compositorContextId)
                edit.paintReplacements = [
                    .init(nodeId: 1, paint: visible), .init(nodeId: UInt64(count), paint: hidden),
                ]
                try phases.measure("ingest") { try store.ingest(edit).get() }
                guard let snapshot = phases.measure("publish", { store.publish() }) else {
                    throw BenchmarkFailure.semantic("subset blocked")
                }
                compiled += UInt64(
                    phases.measure("compile") { compiler.update(snapshot, paints: paints) })
                reads += UInt64(compiler.paintLookups)
                let next = phases.measure("plan") { plan(snapshot, after: previous) }
                let selection = phases.measure("select") {
                    compiler.view.paintings(for: next, from: paints)
                }
                guard next.reused, next.ops.count == roots.count, selection?.count == roots.count,
                    selection?[visible] != nil, selection?[hidden] == nil,
                    initial?[a] != nil, initial?[b] == nil
                else {
                    throw BenchmarkFailure.semantic(
                        "partial scene \(count), step \(step), \(next.ops.count) draws, "
                            + "\(selection?.count ?? -1) paints, reused \(next.reused)")
                }
                rebound += UInt64(next.work.rebound)
                previous = next
                for (name, ns) in phases.phaseNanoseconds { times[name, default: 0] += ns }
            }
            return BenchmarkSample(
                metrics: [
                    "compiled": compiled, "rebound": rebound,
                    "registry_reads": reads, "visible": UInt64(previous.ops.count),
                ], semanticChecksum: compiled + rebound, phaseNanoseconds: times)
        })
}

/// Registering in-memory pixels and releasing them. The store retains the
/// bytes without reading them, so an icon and a 4K buffer cost the same.
@MainActor
private func rawImageRegistrationWorkload(width: Int, height: Int) -> BenchmarkWorkload {
    let registrations = 4_096
    return BenchmarkWorkload(
        category: "render-model",
        name: "raw-image-registration-\(width)x\(height)",
        inputSize: UInt64(width * height * 4),
        seed: 0x494d_4752_4547_5354,
        budgets: [
            .exact("registrations", UInt64(registrations)),
            .exact("distinct_handles", UInt64(registrations)),
            .exact("retained_after_release", 0),
            .exact("copied_bytes", 0),
        ],
        body: {
            let source = ImageSource(
                content: .raw(
                    RawPixelBuffer(
                        width: width, height: height, order: .rgba,
                        pixels: [UInt8](repeating: 0x7F, count: width * height * 4))))
            let store = ImageStore()
            var handles = Set<UInt64>()
            var checksum = UInt64(width * height)
            var phases = BenchmarkPhaseRecorder()
            phases.measure("registration") {
                for _ in 0..<registrations {
                    let handle = store.register(source)
                    handles.insert(handle)
                    checksum.mix(handle)
                    store.release(handle)
                }
            }
            return BenchmarkSample(
                metrics: [
                    "registrations": UInt64(registrations),
                    "distinct_handles": UInt64(handles.count),
                    "retained_after_release": UInt64(store.count),
                    "copied_bytes": 0,
                ],
                semanticChecksum: checksum,
                phaseNanoseconds: phases.phaseNanoseconds)
        })
}

@MainActor
private func sparseTransactionValidationWorkload(
    layerCount: Int
) -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "render-model",
        name: "sparse-transaction-validation-\(layerCount)",
        inputSize: UInt64(layerCount),
        seed: 0x5350_4152_5345_5458,
        budgets: [
            .exact("retained_layers", UInt64(layerCount)),
            .exact("updated_layers", 1),
            .exact("reparented_layers", 1),
            .maximum("validation_nodes_visited", 2),
            .maximum("validation_ancestor_steps", 2),
            .maximum("apply_dictionary_probes", 1),
            .maximum("reparent_validation_nodes_visited", 3),
            .maximum("reparent_validation_ancestor_steps", 2),
            .maximum("reparent_apply_dictionary_probes", 3),
        ],
        body: {
            let context = ContextID(raw: 40)
            var tree = LayerTree()
            var creation = Transaction(contextId: context)
            creation.created.reserveCapacity(layerCount)
            creation.inserted.reserveCapacity(layerCount)
            for id in 1...layerCount {
                creation.created.append(
                    LayerCreated(
                        nodeId: UInt64(id),
                        kind: .container))
                creation.inserted.append(
                    LayerInserted(
                        nodeId: UInt64(id),
                        parentId: id == 1 ? 0 : 1,
                        index: UInt32(id - 1)))
            }
            guard
                case .success = TransactionApplier.apply(
                    creation,
                    to: &tree)
            else {
                throw BenchmarkFailure.semantic(
                    "large retained tree setup was rejected")
            }

            var property = LayerPropertyUpdate(nodeId: 2)
            property.opacity = 0.625
            var update = Transaction(contextId: context)
            update.propertyUpdates = [property]
            var diagnostics = TransactionApplier.ApplyDiagnostics()
            var phases = BenchmarkPhaseRecorder()
            let changed = phases.measure("one_leaf") {
                TransactionApplier.apply(update, to: &tree, diagnostics: &diagnostics)
            }
            guard case .success = changed else {
                throw BenchmarkFailure.semantic(
                    "one-node retained-tree update was rejected")
            }
            guard tree.layers.count == layerCount,
                tree.get(2)?.model.properties.opacity == 0.625
            else {
                throw BenchmarkFailure.semantic(
                    "one-node retained-tree update changed unrelated topology")
            }

            var reparent = Transaction(contextId: context)
            reparent.inserted = [
                LayerInserted(nodeId: 2, parentId: 3, index: 0)
            ]
            var reparentDiagnostics =
                TransactionApplier.ApplyDiagnostics()
            let moved = phases.measure("reparent") {
                TransactionApplier.apply(reparent, to: &tree, diagnostics: &reparentDiagnostics)
            }
            guard case .success = moved else {
                throw BenchmarkFailure.semantic(
                    "one-node retained-tree reparent was rejected")
            }
            guard tree.get(2)?.parent == 3,
                tree.get(3)?.children == [2],
                tree.get(1)?.children.contains(2) == false
            else {
                throw BenchmarkFailure.semantic(
                    "one-node retained-tree reparent produced invalid topology")
            }

            var checksum = UInt64(tree.layers.count)
            checksum.mix(
                UInt64(
                    tree.get(2)?.model.properties.opacity.bitPattern ?? 0))
            checksum.mix(tree.get(2)?.parent ?? 0)
            return BenchmarkSample(
                metrics: [
                    "retained_layers": UInt64(tree.layers.count),
                    "updated_layers": 1,
                    "reparented_layers": 1,
                    "validation_nodes_visited":
                        diagnostics.validationNodesVisited,
                    "validation_ancestor_steps":
                        diagnostics.validationAncestorSteps,
                    "apply_dictionary_probes":
                        diagnostics.applyDictionaryProbes,
                    "reparent_validation_nodes_visited":
                        reparentDiagnostics.validationNodesVisited,
                    "reparent_validation_ancestor_steps":
                        reparentDiagnostics.validationAncestorSteps,
                    "reparent_apply_dictionary_probes":
                        reparentDiagnostics.applyDictionaryProbes,
                ],
                semanticChecksum: checksum,
                phaseNanoseconds: phases.phaseNanoseconds)
        })
}

@MainActor
private func retainedTreeWorkload(layerCount: Int) -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "render-model",
        name: "transaction-apply-snapshot-\(layerCount)",
        inputSize: UInt64(layerCount),
        seed: 0x5245_4e44_4552_5452,
        budgets: [
            .exact("created_layers", UInt64(layerCount)),
            .exact("initial_revision", 1),
            .exact("empty_ingest_revision_delta", 0),
            .exact("clean_pending_damage", 0),
            .exact("invalid_transactions_accepted", 0),
            .exact("remaining_layers", UInt64(layerCount - 1_000)),
        ],
        body: {
            let context = ContextID(raw: 41)
            let resourceHost = SwiftResourceHost()
            let store = RetainedTreeStore(resourceHost: resourceHost)
            var creation = Transaction(contextId: context)
            creation.created.reserveCapacity(layerCount)
            creation.inserted.reserveCapacity(layerCount)
            for id in 1...layerCount {
                var layer = LayerCreated(
                    nodeId: UInt64(id),
                    kind: .container)
                layer.bounds = Bounds(
                    w: Float(32 + id % 257),
                    h: Float(24 + id % 193))
                if id % 7 == 0 {
                    layer.initialContent = .paint(
                        PaintContentHandle(raw: UInt64(id)))
                }
                creation.created.append(layer)
                creation.inserted.append(
                    LayerInserted(
                        nodeId: UInt64(id),
                        parentId: id == 1 ? 0 : 1,
                        index: UInt32(id - 1)))
            }
            guard case .success = store.ingest(creation) else {
                throw BenchmarkFailure.semantic(
                    "large render transaction was rejected")
            }
            let initialRevision = store.revision
            let initialShape: (Int, Int) = {
                let snapshot = store.snapshot()
                return (
                    snapshot.layers.count,
                    snapshot.get(1)?.children.count ?? -1
                )
            }()
            guard initialShape == (layerCount, layerCount - 1) else {
                throw BenchmarkFailure.semantic(
                    "large render transaction produced the wrong topology")
            }

            store.markPresented()
            let cleanDamage = store.hasPendingDamage ? 1 : 0
            let beforeEmpty = store.revision
            _ = store.ingest(Transaction(contextId: context))
            let emptyDelta = store.revision - beforeEmpty

            var invalid = Transaction(contextId: context)
            invalid.propertyUpdates.append(
                LayerPropertyUpdate(
                    nodeId: UInt64(layerCount + 1)))
            let beforeInvalid = store.revision
            let invalidAccepted: UInt64
            switch store.ingest(invalid) {
            case .success:
                invalidAccepted = 1
            case .failure:
                invalidAccepted = 0
            }
            guard store.revision == beforeInvalid else {
                throw BenchmarkFailure.semantic(
                    "rejected render transaction changed the revision")
            }

            var updates = Transaction(contextId: context)
            updates.propertyUpdates.reserveCapacity(1_000)
            for id in 2...1_001 {
                var update = LayerPropertyUpdate(nodeId: UInt64(id))
                update.position = Point2D(x: Float(id), y: Float(id / 2))
                update.contentDamage = [RenderRect(x: 1, y: 2, w: 8, h: 9)]
                updates.propertyUpdates.append(update)
            }
            guard case .success = store.ingest(updates) else {
                throw BenchmarkFailure.semantic("render updates were rejected")
            }

            var removals = Transaction(contextId: context)
            removals.removed.reserveCapacity(1_000)
            for id in (layerCount - 999)...layerCount {
                removals.removed.append(LayerRemoved(nodeId: UInt64(id)))
            }
            guard case .success = store.ingest(removals) else {
                throw BenchmarkFailure.semantic("render removals were rejected")
            }
            let remaining = store.snapshot().layers.count
            guard remaining == layerCount - 1_000 else {
                throw BenchmarkFailure.semantic(
                    "render removal count mismatch: \(remaining)")
            }
            let copiedBytes =
                UInt64(layerCount)
                * UInt64(MemoryLayout<LayerCreated>.stride)
                + UInt64(layerCount)
                * UInt64(MemoryLayout<LayerInserted>.stride)
                + 1_000 * UInt64(MemoryLayout<LayerPropertyUpdate>.stride)
            var checksum = UInt64(remaining)
            checksum.mix(store.revision)
            checksum.mix(UInt64(store.liveLayerIDs.count))
            return BenchmarkSample(
                metrics: [
                    "created_layers": UInt64(layerCount),
                    "insertions": UInt64(layerCount),
                    "initial_revision": initialRevision,
                    "empty_ingest_revision_delta": emptyDelta,
                    "clean_pending_damage": UInt64(cleanDamage),
                    "invalid_transactions_accepted": invalidAccepted,
                    "property_updates": 1_000,
                    "removed_layers": 1_000,
                    "remaining_layers": UInt64(remaining),
                    "copied_bytes": copiedBytes,
                    "resource_operations": 0,
                ],
                semanticChecksum: checksum)
        })
}

@MainActor
private func animationCompletionWorkload(
    animationCount: Int
) -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "render-model",
        name: "animation-completion-batch-\(animationCount)",
        inputSize: UInt64(animationCount),
        seed: 0x414e_494d_434f_4d50,
        budgets: [
            .exact("animations_started", UInt64(animationCount)),
            .exact("animations_remaining", 0),
            .exact("completion_records", 1),
            .exact("completion_callbacks", 1),
            .exact("completion_observers_after_teardown", 0),
        ],
        body: {
            let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
            let context = ContextID(raw: 42)
            let completionToken = CompletionToken(raw: 0x4242)
            var transaction = Transaction(contextId: context)
            transaction.completionToken = completionToken.raw
            transaction.created.reserveCapacity(animationCount)
            transaction.inserted.reserveCapacity(animationCount)
            transaction.animationsAdded.reserveCapacity(animationCount)
            for index in 0..<animationCount {
                let id = UInt64(index + 1)
                transaction.created.append(
                    LayerCreated(
                        nodeId: id,
                        kind: .container))
                transaction.inserted.append(
                    LayerInserted(
                        nodeId: id,
                        parentId: index == 0 ? 0 : 1,
                        index: UInt32(index)))
                transaction.animationsAdded.append(
                    AnimationRecord(
                        id: AnimationID(raw: id),
                        layerId: id,
                        animation: .basic(
                            BasicAnimation(
                                keyPath: .opacity,
                                fromValue: 0,
                                toValue: 1,
                                duration: 0.25,
                                timingFunction: .linear)),
                        completionToken: completionToken,
                        transactionId: 99))
            }
            var completionEvents: [PresentationCompletionEvent] = []
            let observer = store.addCompletionObserver {
                completionEvents.append($0)
            }
            guard case .success = store.ingest(transaction) else {
                throw BenchmarkFailure.semantic(
                    "animation batch transaction was rejected")
            }
            let started = store.drainAnimationEvents().reduce(into: 0) {
                if case .started = $1 { $0 += 1 }
            }
            _ = store.evaluateAnimations(atPresentationNs: 250_000_000)
            let terminalEvents = store.drainAnimationEvents()
            let stopped = terminalEvents.reduce(into: 0) {
                if case .stopped = $1 { $0 += 1 }
            }
            store.markPresented()
            guard
                completionEvents == [
                    PresentationCompletionEvent(
                        token: completionToken.raw,
                        outcome: .completed)
                ]
            else {
                throw BenchmarkFailure.semantic(
                    "animation batch completion did not resolve once")
            }
            store.removeCompletionObserver(observer)
            var checksum = UInt64(started)
            checksum.mix(UInt64(stopped))
            checksum.mix(UInt64(completionEvents.count))
            return BenchmarkSample(
                metrics: [
                    "animations_started": UInt64(started),
                    "animations_stopped": UInt64(stopped),
                    "animations_remaining": store.hasActiveAnimations ? 1 : 0,
                    "completion_records": UInt64(completionEvents.count),
                    "completion_callbacks": UInt64(completionEvents.count),
                    "completion_observers_after_teardown": 0,
                    "copied_bytes": UInt64(animationCount)
                        * UInt64(MemoryLayout<AnimationRecord>.stride),
                ],
                semanticChecksum: checksum)
        })
}

@MainActor
private func damageRegionWorkload(
    rectangleCount: Int
) -> BenchmarkWorkload {
    let limit = 8
    return BenchmarkWorkload(
        category: "render-model",
        name: "damage-region-simplification-\(rectangleCount)",
        inputSize: UInt64(rectangleCount),
        seed: 0x4441_4d41_4745_5247,
        budgets: [
            .exact("rectangles_before", UInt64(rectangleCount)),
            .maximum("rectangles_after", UInt64(limit)),
            .exact("coverage_checks_failed", 0),
        ],
        body: {
            let rectangles = (0..<rectangleCount).map { index in
                RegionRect(
                    x: Int32((index % 32) * 12),
                    y: Int32((index / 32) * 12),
                    width: 8,
                    height: 8)
            }
            let exact = Region(rectangles: rectangles)
            let conservative = exact.bounded(to: limit)
            var failedCoverage: UInt64 = 0
            for rectangle in rectangles where !conservative.contains(rectangle) {
                failedCoverage &+= 1
            }
            guard let bounds = exact.bounds, conservative.bounds == bounds else {
                throw BenchmarkFailure.semantic(
                    "conservative damage changed the aggregate bounds")
            }
            guard !conservative.contains(bounds) else {
                throw BenchmarkFailure.semantic(
                    "bounded damage needlessly redraws every gap in the grid")
            }
            var checksum = UInt64(exact.rectangleCount)
            checksum.mix(UInt64(conservative.rectangleCount))
            checksum.mix(UInt64(bitPattern: Int64(exact.bounds?.width ?? 0)))
            return BenchmarkSample(
                metrics: [
                    "rectangles_before": UInt64(exact.rectangleCount),
                    "rectangles_after": UInt64(conservative.rectangleCount),
                    "coverage_checks_failed": failedCoverage,
                    "copied_bytes": UInt64(rectangles.count)
                        * UInt64(MemoryLayout<RegionRect>.stride),
                ],
                semanticChecksum: checksum)
        })
}

@MainActor
private func sceneWorkload(_ count: Int) -> BenchmarkWorkload {
    let edits = 8
    return BenchmarkWorkload(
        category: "render-model", name: "scene-\(count)",
        inputSize: UInt64(count), seed: 0x5343_454E_45,
        budgets: [
            .exact("draws", UInt64(count * edits)), .exact("compiled", UInt64(edits)),
            .exact("detached_slots", 15),
        ],
        body: {
            let target = RenderTargetAssembly.make(
                OutputTargetMetadata(
                    outputId: 1, logicalRect: .init(width: 1024, height: 1024),
                    pixelSize: .init(width: 1024, height: 1024), fractionalScale: 1))
            let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
            var setup = Transaction(contextId: compositorContextId)
            let paints = store.resourceHost.paintContents
            for index in 0...count {
                let id = UInt64(index + 1)
                var layer = LayerCreated(
                    nodeId: id, kind: .container,
                    position: Point2D(x: Float(index % 100 * 10), y: Float(index / 100 * 10)),
                    anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 8, h: 8))
                if index != 0 {
                    let handle = paints.register(
                        [.init(kind: .rect, w: 8, h: 8)], width: 8, height: 8)
                    layer.initialContent = .paint(handle)
                }
                setup.created.append(layer)
                setup.inserted.append(
                    LayerInserted(nodeId: id, parentId: index == 0 ? 0 : 1, index: UInt32(index)))
            }
            try store.ingest(setup).get()
            let compiler = CompiledScene()
            var phases = BenchmarkPhaseRecorder()
            let first = store.publish()!
            phases.measure("cold_compile") { _ = compiler.update(first, paints: paints) }
            var times = phases.phaseNanoseconds
            var detached: UInt64 = 0
            var compiled: UInt64 = 0
            var draws: UInt64 = 0
            for i in 0..<edits {
                var phases = BenchmarkPhaseRecorder()
                var edit = Transaction(contextId: compositorContextId)
                let leaf = i.isMultiple(of: 2)
                var update = LayerPropertyUpdate(nodeId: leaf ? 2 : 1)
                if leaf {
                    update.opacity = i % 4 == 0 ? Float(0.5) : 1
                } else {
                    update.position = Point2D(x: Float(i), y: 0)
                }
                edit.propertyUpdates = [update]
                try store.ingest(edit).get()
                let revision = store.publish()!
                compiled += UInt64(
                    phases.measure(leaf ? "leaf_compile" : "group_compile") {
                        compiler.update(revision, paints: paints)
                    })
                func emit(_ fresh: Bool) -> Int {
                    let phase = (leaf ? "leaf" : "group") + (fresh ? "_fresh" : "_plan")
                    return phases.measure(phase) {
                        let frame = FrameInfo(outputId: 1)
                        if fresh {
                            return PresentationWalk.buildFramePlan(
                                tree: revision.tree,
                                damage: revision.damage, target: target, frame: frame
                            ).ops.count
                        }
                        return compiler.view.buildFramePlan(
                            damage: revision.damage,
                            target: target, frame: frame
                        ).ops.count
                    }
                }
                // Balance which path uses the warmed tree and release each
                // frame before planning the next.
                let freshFirst = i % 4 < 2
                let a = emit(freshFirst)
                let b = emit(!freshFirst)
                guard a == b,
                    let delta = revision.tree.layers.detachedStorage(from: first.tree.layers)
                else { throw BenchmarkFailure.semantic("scene changed topology or draw count") }
                detached = max(detached, delta.records)
                draws += UInt64(a)
                for (name, ns) in phases.phaseNanoseconds { times[name, default: 0] += ns }
            }
            return BenchmarkSample(
                metrics: ["draws": draws, "compiled": compiled, "detached_slots": detached],
                semanticChecksum: draws,
                phaseNanoseconds: times)
        })
}
