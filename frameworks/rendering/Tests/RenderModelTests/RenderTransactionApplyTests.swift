import Testing

@testable import RenderModel

extension Result where Success == Void {
    fileprivate var succeeded: Bool {
        if case .success = self { return true }
        return false
    }

    fileprivate var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

@MainActor
@Suite struct RenderTransactionApplyTests {
    @Test func renderTransactionApply() {
        let ctx = ContextID(raw: 1)

        // --- created: new node carries initial state + damage ---
        var tree = LayerTree()
        var t = Transaction(contextId: ctx)
        var c = LayerCreated(nodeId: 1, kind: .container)
        c.position = Point2D(x: 5, y: 6)
        c.bounds = Bounds(w: 100, h: 50)
        c.opacity = 0.8
        c.initialContent = .paint(PaintContentHandle(raw: 7))
        t.created.append(c)
        TransactionApplier.apply(t, to: &tree)
        let n1 = tree.get(1)
        #expect(n1?.model.properties.position == Point2D(x: 5, y: 6), "created-position")
        #expect(n1?.model.properties.opacity == 0.8, "created-opacity")
        #expect(n1?.model.content == .paint(PaintContentHandle(raw: 7)), "created-content")
        #expect(
            n1?.presentation.content == .paint(PaintContentHandle(raw: 7)), "created-content-mirror"
        )
        #expect(
            n1?.damage.flags.content == true && n1?.damage.flags.structure == true, "created-damage"
        )

        // --- created on existing node: bounds change damages ---
        var t2 = Transaction(contextId: ctx)
        var c2 = LayerCreated(nodeId: 1, kind: .container)
        c2.bounds = Bounds(w: 200, h: 80)  // changed
        c2.initialContent = .none  // leave content untouched
        t2.created.append(c2)
        TransactionApplier.apply(t2, to: &tree)
        let n1b = tree.get(1)
        #expect(n1b?.model.properties.bounds == Bounds(w: 200, h: 80), "recreate-bounds")
        #expect(n1b?.model.content == .paint(PaintContentHandle(raw: 7)), "recreate-keeps-content")
        #expect(n1b?.damage.flags.backingReallocate == true, "recreate-backing-realloc")

        // --- insert: child wiring + root routing ---
        var t3 = Transaction(contextId: ctx)
        t3.created.append(LayerCreated(nodeId: 2, kind: .container))
        t3.inserted.append(LayerInserted(nodeId: 1, parentId: 0, index: 0))  // root
        t3.inserted.append(LayerInserted(nodeId: 2, parentId: 1, index: 0))  // child of 1
        TransactionApplier.apply(t3, to: &tree)
        #expect(tree.roots(for: ctx) == [1], "insert-root-routing")
        #expect(tree.get(2)?.parent == 1 && tree.get(1)?.children == [2], "insert-child")

        // Missing parents and cycles reject atomically.
        var invalid = Transaction(contextId: ctx)
        invalid.created.append(LayerCreated(nodeId: 3, kind: .container))
        invalid.inserted.append(LayerInserted(nodeId: 3, parentId: 999, index: 0))
        let missingParentResult = TransactionApplier.apply(invalid, to: &tree)
        if case .failure(let error) = missingParentResult {
            #expect(error == .insertion(nodeID: 3, parentID: 999, reason: .missingParentLayer))
        } else {
            Issue.record("missing-parent transaction unexpectedly succeeded")
        }
        #expect(tree.get(3) == nil)

        var t4 = Transaction(contextId: ctx)
        t4.inserted.append(LayerInserted(nodeId: 1, parentId: 2, index: 0))
        let cycleResult = TransactionApplier.apply(t4, to: &tree)
        if case .failure(let error) = cycleResult {
            #expect(error == .insertion(nodeID: 1, parentID: 2, reason: .layerCycle))
        } else {
            Issue.record("cyclic transaction unexpectedly succeeded")
        }
        #expect(tree.get(1)?.parent == nil && tree.roots(for: ctx).contains(1))

        // --- detach + remove ---
        var t5 = Transaction(contextId: ctx)
        t5.detached.append(LayerDetached(nodeId: 2))
        TransactionApplier.apply(t5, to: &tree)
        #expect(tree.get(2)?.parent == nil && tree.get(1)?.children == [], "detach")
        var t6 = Transaction(contextId: ctx)
        t6.removed.append(LayerRemoved(nodeId: 3))
        TransactionApplier.apply(t6, to: &tree)
        #expect(tree.get(3) == nil && !tree.roots(for: ctx).contains(3), "remove")

        // --- property update: sparse model writes ---
        var t7 = Transaction(contextId: ctx)
        var pu = LayerPropertyUpdate(nodeId: 1)
        pu.opacity = 0.25
        pu.position = Point2D(x: 11, y: 22)
        t7.propertyUpdates.append(pu)
        TransactionApplier.apply(t7, to: &tree)
        #expect(tree.get(1)?.model.properties.opacity == 0.25, "pu-opacity")
        #expect(tree.get(1)?.model.properties.position == Point2D(x: 11, y: 22), "pu-position")
        #expect(tree.get(1)?.damage.flags.property == true, "pu-damage-property")

        // bounds write resizes clip + bumps revision.
        var t8 = Transaction(contextId: ctx)
        var pu8 = LayerPropertyUpdate(nodeId: 1)
        // First install a clip, then resize via bounds.
        pu8.clip = .some(
            RenderClip(
                rect: (0, 0, 200, 80), radii: (0, 0, 0, 0), antiAlias: true,
                transform: .identity))
        pu8.bounds = Bounds(w: 300, h: 120)
        t8.propertyUpdates.append(pu8)
        TransactionApplier.apply(t8, to: &tree)
        let clip = tree.get(1)!.model.properties.clip
        #expect(clip != nil && clip!.rect.2 == 300 && clip!.rect.3 == 120, "pu-bounds-resizes-clip")

        // clip clear via double-optional .some(nil).
        var t9 = Transaction(contextId: ctx)
        var pu9 = LayerPropertyUpdate(nodeId: 1)
        pu9.clip = .some(nil)
        t9.propertyUpdates.append(pu9)
        TransactionApplier.apply(t9, to: &tree)
        #expect(tree.get(1)?.model.properties.clip == nil, "pu-clip-clear")

        // --- visual style + shadow deltas ---
        var t10 = Transaction(contextId: ctx)
        var pu10 = LayerPropertyUpdate(nodeId: 1)
        var vs = VisualStyle()
        vs.backgroundColor = .init(1, 0, 0, 1)
        pu10.visualStyle = .set(vs)
        pu10.shadow = .set(LayerShadow(blurRadius: 4, color: .init(0, 0, 0, 1)))
        t10.propertyUpdates.append(pu10)
        TransactionApplier.apply(t10, to: &tree)
        let styleGot = tree.get(1)!.model.visualStyle
        #expect(
            styleGot?.backgroundColor == .init(1, 0, 0, 1),
            "pu-style-set")
        #expect(styleGot?.shadow?.blurRadius == 4, "pu-shadow-patched-after-style")

        var styleProperties = Transaction(contextId: ctx)
        var stylePropertyUpdate = LayerPropertyUpdate(nodeId: 1)
        stylePropertyUpdate.foregroundVibrancy = .dark
        stylePropertyUpdate.cornerRadii = (1, 2, 3, 4)
        stylePropertyUpdate.borderTop = BorderEdge(
            width: 2, color: .init(0.2, 0.4, 0.6, 0.8))
        styleProperties.propertyUpdates.append(stylePropertyUpdate)
        TransactionApplier.apply(styleProperties, to: &tree)
        #expect(tree.get(1)?.foregroundVibrancy == .dark)
        let patchedRadii = tree.get(1)?.model.visualStyle?.cornerRadii
        #expect(
            patchedRadii?.0 == 1 && patchedRadii?.1 == 2
                && patchedRadii?.2 == 3 && patchedRadii?.3 == 4)
        #expect(
            tree.get(1)?.model.visualStyle?.borderTop
                == BorderEdge(width: 2, color: .init(0.2, 0.4, 0.6, 0.8)))

        // re-setting the identical style changes nothing.
        let beforeNoop = tree.get(1)!
        var t11 = Transaction(contextId: ctx)
        var pu11 = LayerPropertyUpdate(nodeId: 1)
        pu11.visualStyle = .set(tree.get(1)!.model.visualStyle!)
        t11.propertyUpdates.append(pu11)
        TransactionApplier.apply(t11, to: &tree)
        #expect(
            tree.get(1)!.model == beforeNoop.model && tree.get(1)!.damage == beforeNoop.damage,
            "pu-style-noop-suppressed")

        // shadow on a styleless layer creates a default style.
        var tree2 = LayerTree()
        tree2.insertLayer(Layer(id: 50, kind: .container))
        var t12 = Transaction(contextId: ctx)
        var pu12 = LayerPropertyUpdate(nodeId: 50)
        pu12.shadow = .set(LayerShadow(blurRadius: 2, color: .init(0, 0, 0, 1)))
        t12.propertyUpdates.append(pu12)
        TransactionApplier.apply(t12, to: &tree2)
        #expect(
            tree2.get(50)?.model.visualStyle?.shadow?.blurRadius == 2, "pu-shadow-creates-style")

        // --- content delta + mirror, same-handle suppression ---
        var t13 = Transaction(contextId: ctx)
        var pu13 = LayerPropertyUpdate(nodeId: 50)
        pu13.content = .external(ClientSurfaceID(raw: 9))
        t13.propertyUpdates.append(pu13)
        TransactionApplier.apply(t13, to: &tree2)
        #expect(
            tree2.get(50)?.model.content == .external(ClientSurfaceID(raw: 9))
                && tree2.get(50)?.presentation.content == .external(ClientSurfaceID(raw: 9)),
            "pu-content-mirror")
        let modelAfterContent = tree2.get(50)!.model
        // The same surface again changes nothing; with content damage it is
        // a new frame of the surface, damaged there.
        var presented = tree2.get(50)!
        presented.damage = DamageState()
        tree2.insertLayer(presented)
        var republish = Transaction(contextId: ctx)
        var republished = LayerPropertyUpdate(nodeId: 50)
        republished.content = .external(ClientSurfaceID(raw: 9))
        republish.propertyUpdates.append(republished)
        TransactionApplier.apply(republish, to: &tree2)
        #expect(tree2.get(50)!.damage == DamageState(), "pu-content-same-suppressed")
        var t14 = Transaction(contextId: ctx)
        var pu14 = LayerPropertyUpdate(nodeId: 50)
        pu14.content = .external(ClientSurfaceID(raw: 9))
        pu14.contentDamage = [RenderRect(x: 1, y: 2, w: 3, h: 4)]
        t14.propertyUpdates.append(pu14)
        TransactionApplier.apply(t14, to: &tree2)
        #expect(
            tree2.get(50)!.model == modelAfterContent, "pu-content-same-keeps-model")
        #expect(
            tree2.get(50)!.damage
                == DamageState(
                    flags: InvalidationFlags(content: true),
                    localContentRects: [RenderRect(x: 1, y: 2, w: 3, h: 4)]),
            "pu-content-same-damages-content")
        // clearing content resets the content sample.
        var t15 = Transaction(contextId: ctx)
        var pu15 = LayerPropertyUpdate(nodeId: 50)
        pu15.content = .none
        t15.propertyUpdates.append(pu15)
        TransactionApplier.apply(t15, to: &tree2)
        #expect(
            tree2.get(50)?.model.content == LayerContent.none
                && tree2.get(50)?.presentation.contentSample == ContentSample(),
            "pu-content-clear-resets-sample")

        // --- compound frame ---
        var t16 = Transaction(contextId: ctx)
        var pu16 = LayerPropertyUpdate(nodeId: 50)
        pu16.frame = Frame(left: 10, top: 20, right: 110, bottom: 70)
        t16.propertyUpdates.append(pu16)
        TransactionApplier.apply(t16, to: &tree2)
        #expect(
            tree2.get(50)?.model.properties.position == Point2D(x: 10, y: 20), "pu-frame-position")
        #expect(tree2.get(50)?.model.properties.bounds == Bounds(w: 100, h: 50), "pu-frame-bounds")
    }

    /// Rows of a surface damage their own part of the layer only while the
    /// layer shows the same sample at its own size.
    @Test func surfaceContentDamageStaysLocalOnlyForAnUnmovedSample() {
        let ctx = ContextID(raw: 7)
        let surface = ClientSurfaceID(raw: 9)
        let rows = [
            RenderRect(x: 0, y: 10, w: 100, h: 4), RenderRect(x: 90, y: 40, w: 4, h: 4),
        ]
        func sample(height: Float) -> ContentSample {
            ContentSample(
                sourceSurfaceId: 3, srcSize: (100, height),
                logicalSize: Bounds(w: 100, h: height))
        }
        /// Damage after a frame of `surface` arrives carrying `damage` and
        /// `next`, on a layer of `bounds` that showed `shown`.
        func damage(
            bounds: Bounds, shown: ContentSample, next: ContentSample, damage: [RenderRect]?
        ) -> DamageState {
            var tree = LayerTree()
            tree.insertLayer(Layer(id: 1, kind: .container))
            var first = Transaction(contextId: ctx)
            var attach = LayerPropertyUpdate(nodeId: 1)
            attach.bounds = bounds
            attach.content = .external(surface)
            attach.contentSample = shown
            first.propertyUpdates.append(attach)
            TransactionApplier.apply(first, to: &tree)
            var presented = tree.get(1)!
            presented.damage = DamageState()
            tree.insertLayer(presented)
            var second = Transaction(contextId: ctx)
            var frame = LayerPropertyUpdate(nodeId: 1)
            frame.content = .external(surface)
            frame.contentDamage = damage
            frame.contentSample = next
            second.propertyUpdates.append(frame)
            TransactionApplier.apply(second, to: &tree)
            return tree.get(1)!.damage
        }
        /// Whether `state` damages all of the layer's content.
        func whole(_ state: DamageState) -> Bool {
            state.flags.content && state.localContentRects == nil
        }
        let fitted = Bounds(w: 100, h: 50)
        let local = damage(
            bounds: fitted, shown: sample(height: 50), next: sample(height: 50), damage: rows)
        #expect(local.flags.content && local.localContentRects == rows)
        // No rows named: every pixel may have changed.
        #expect(
            whole(
                damage(
                    bounds: fitted, shown: sample(height: 50), next: sample(height: 50),
                    damage: nil)))
        // The sample changed, so the rows moved on the layer.
        #expect(
            whole(
                damage(
                    bounds: fitted, shown: sample(height: 40), next: sample(height: 50),
                    damage: rows)))
        // The layer stretches the content across other bounds.
        #expect(
            whole(
                damage(
                    bounds: Bounds(w: 100, h: 80), shown: sample(height: 50),
                    next: sample(height: 50), damage: rows)))
    }

    @Test func orderedInsertionsRejectAnIntroducedCycleAtomically() {
        let context = ContextID(raw: 7)
        var tree = LayerTree()
        var transaction = Transaction(contextId: context)
        transaction.created = [
            LayerCreated(nodeId: 1, kind: .container),
            LayerCreated(nodeId: 2, kind: .container),
        ]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
            LayerInserted(nodeId: 1, parentId: 2, index: 0),
        ]

        let result = TransactionApplier.apply(transaction, to: &tree)

        #expect(
            result.failure
                == .insertion(
                    nodeID: 1,
                    parentID: 2,
                    reason: .layerCycle))
        #expect(tree.layers.isEmpty)
        #expect(tree.roots(for: context).isEmpty)
    }

    @Test func detachmentBeforeRemovalPreservesUpdatedDescendant() {
        let context = ContextID(raw: 8)
        var tree = LayerTree()
        var setup = Transaction(contextId: context)
        setup.created = [
            LayerCreated(nodeId: 1, kind: .container),
            LayerCreated(nodeId: 2, kind: .container),
        ]
        setup.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        #expect(TransactionApplier.apply(setup, to: &tree).succeeded)

        var update = LayerPropertyUpdate(nodeId: 2)
        update.opacity = 0.25
        var transaction = Transaction(contextId: context)
        transaction.detached = [LayerDetached(nodeId: 2)]
        transaction.removed = [LayerRemoved(nodeId: 1)]
        transaction.propertyUpdates = [update]

        #expect(TransactionApplier.apply(transaction, to: &tree).succeeded)
        #expect(tree.get(1) == nil)
        #expect(tree.get(2)?.parent == nil)
        #expect(tree.get(2)?.model.properties.opacity == 0.25)
    }

    @Test func batchRemovalPreservesSurvivingRootAndSiblingOrder() {
        let context = ContextID(raw: 9)
        var tree = LayerTree()
        var setup = Transaction(contextId: context)
        let parents: [UInt64] = [0, 0, 0, 1, 1, 1, 1, 5, 8, 2]
        for (index, parent) in parents.enumerated() {
            let id = UInt64(index + 1)
            setup.created.append(LayerCreated(nodeId: id, kind: .container))
            setup.inserted.append(LayerInserted(nodeId: id, parentId: parent, index: .max))
        }
        #expect(TransactionApplier.apply(setup, to: &tree).succeeded)

        var removal = Transaction(contextId: context)
        // 8 is below 5, 7 appears twice, and 99 is absent.
        removal.removed = [5, 2, 7, 8, 7, 99].map { LayerRemoved(nodeId: $0) }
        #expect(TransactionApplier.apply(removal, to: &tree).succeeded)
        #expect(tree.roots(for: context) == [1, 3])
        #expect(tree.get(1)?.children == [4, 6])
        #expect(tree.layers.keys.sorted() == [1, 3, 4, 6])

        removal.removed = [LayerRemoved(nodeId: 3), LayerRemoved(nodeId: 1)]
        #expect(TransactionApplier.apply(removal, to: &tree).succeeded)
        #expect(tree.layers.isEmpty)
        #expect(tree.contextRoots[context] == nil)
    }

    @Test func reparentingBeforeRemovalUsesFinalTopology() {
        let context = ContextID(raw: 9)
        var tree = LayerTree()
        var setup = Transaction(contextId: context)
        setup.created = [
            LayerCreated(nodeId: 1, kind: .container),
            LayerCreated(nodeId: 2, kind: .container),
            LayerCreated(nodeId: 3, kind: .container),
        ]
        setup.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 3, parentId: 0, index: 1),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        #expect(TransactionApplier.apply(setup, to: &tree).succeeded)

        var update = LayerPropertyUpdate(nodeId: 2)
        update.position = Point2D(x: 17, y: 23)
        var transaction = Transaction(contextId: context)
        transaction.inserted = [
            LayerInserted(nodeId: 2, parentId: 3, index: 0)
        ]
        transaction.removed = [LayerRemoved(nodeId: 1)]
        transaction.propertyUpdates = [update]

        #expect(TransactionApplier.apply(transaction, to: &tree).succeeded)
        #expect(tree.get(1) == nil)
        #expect(tree.get(2)?.parent == 3)
        #expect(tree.get(3)?.children == [2])
        #expect(
            tree.get(2)?.model.properties.position
                == Point2D(
                    x: 17,
                    y: 23))
    }

    @Test func propertyUpdateUnderRemovalRootRejectsAtomically() {
        let context = ContextID(raw: 10)
        var tree = LayerTree()
        var setup = Transaction(contextId: context)
        setup.created = [
            LayerCreated(nodeId: 1, kind: .container),
            LayerCreated(nodeId: 2, kind: .container),
        ]
        setup.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        #expect(TransactionApplier.apply(setup, to: &tree).succeeded)

        var update = LayerPropertyUpdate(nodeId: 2)
        update.opacity = 0.4
        var transaction = Transaction(contextId: context)
        transaction.removed = [LayerRemoved(nodeId: 1)]
        transaction.propertyUpdates = [update]

        #expect(
            TransactionApplier.apply(
                transaction,
                to: &tree
            ).failure == .propertyUpdateMissingLayer(nodeID: 2))
        #expect(tree.get(1)?.children == [2])
        #expect(tree.get(2)?.parent == 1)
        #expect(tree.get(2)?.model.properties.opacity == 1)
    }

    @Test func malformedTopologyFailsClosed() {
        var first = Layer(id: 1, kind: .container)
        first.parent = 2
        first.children = [2]
        var second = Layer(id: 2, kind: .container)
        second.parent = 1
        second.children = [1]
        var tree = LayerTree()
        tree.insertLayer(first)
        tree.insertLayer(second)

        var transaction = Transaction(contextId: ContextID(raw: 11))
        transaction.propertyUpdates = [LayerPropertyUpdate(nodeId: 1)]

        #expect(
            TransactionApplier.apply(
                transaction,
                to: &tree
            ).failure == .invalidTopology(nodeID: 1))
        #expect(tree.get(1)?.parent == 2)
        #expect(tree.get(2)?.parent == 1)
    }

    @Test func propertyUpdatesShareAncestorValidationButKeepWriteOrder() {
        let context = ContextID(raw: 13)
        var tree = LayerTree()
        var setup = Transaction(contextId: context)
        var transaction = Transaction(contextId: context)
        for id: UInt64 in 1...257 {
            setup.created.append(LayerCreated(nodeId: id, kind: .container))
            setup.inserted.append(
                LayerInserted(nodeId: id, parentId: id == 1 ? 0 : 1, index: .max))
            if id > 1 {
                var update = LayerPropertyUpdate(nodeId: id)
                update.opacity = 0.5
                transaction.propertyUpdates.append(update)
            }
        }
        #expect(TransactionApplier.apply(setup, to: &tree).succeeded)
        var last = LayerPropertyUpdate(nodeId: 2)
        last.opacity = 0.25
        transaction.propertyUpdates.append(last)
        var diagnostics = TransactionApplier.ApplyDiagnostics()
        #expect(
            TransactionApplier.apply(
                transaction, to: &tree, diagnostics: &diagnostics
            ).succeeded)
        #expect(diagnostics.validationAncestorSteps == 257)
        #expect(diagnostics.validationNodesVisited == 257)
        #expect(tree.get(2)?.model.properties.opacity == 0.25)
        #expect(tree.get(257)?.model.properties.opacity == 0.5)

        // The next transaction has different final parents and removals.
        // A late invalid update must reject even the valid prefix.
        transaction.inserted = [LayerInserted(nodeId: 257, parentId: 256, index: 0)]
        transaction.removed = [LayerRemoved(nodeId: 256)]
        transaction.propertyUpdates.removeAll { $0.nodeId == 256 }
        transaction.propertyUpdates.removeLast()
        #expect(
            TransactionApplier.apply(
                transaction, to: &tree
            ).failure == .propertyUpdateMissingLayer(nodeID: 257))
        #expect(tree.get(2)?.model.properties.opacity == 0.25)
        #expect(tree.get(257)?.parent == 1)
    }

    @Test func sparseValidationDoesNotVisitUnrelatedLayers() {
        let layerCount = 2_048
        let context = ContextID(raw: 12)
        var tree = LayerTree()
        var setup = Transaction(contextId: context)
        setup.created.reserveCapacity(layerCount)
        setup.inserted.reserveCapacity(layerCount)
        for id in 1...layerCount {
            setup.created.append(
                LayerCreated(
                    nodeId: UInt64(id),
                    kind: .container))
            setup.inserted.append(
                LayerInserted(
                    nodeId: UInt64(id),
                    parentId: id == 1 ? 0 : 1,
                    index: UInt32(id - 1)))
        }
        #expect(TransactionApplier.apply(setup, to: &tree).succeeded)

        var update = LayerPropertyUpdate(nodeId: 2)
        update.opacity = 0.75
        var transaction = Transaction(contextId: context)
        transaction.propertyUpdates = [update]
        var diagnostics = TransactionApplier.ApplyDiagnostics()

        #expect(
            TransactionApplier.apply(
                transaction,
                to: &tree,
                diagnostics: &diagnostics
            ).succeeded)
        #expect(diagnostics.validationNodesVisited == 2)
        #expect(diagnostics.validationAncestorSteps == 2)
        #expect(diagnostics.applyDictionaryProbes == 1)
        #expect(tree.layers.count == layerCount)

        var reparent = Transaction(contextId: context)
        reparent.inserted = [LayerInserted(nodeId: 2, parentId: 3, index: 0)]
        diagnostics = TransactionApplier.ApplyDiagnostics()
        #expect(
            TransactionApplier.apply(
                reparent,
                to: &tree,
                diagnostics: &diagnostics
            ).succeeded)
        #expect(diagnostics.validationNodesVisited <= 3)
        #expect(diagnostics.validationAncestorSteps <= 2)
        #expect(diagnostics.applyDictionaryProbes <= 3)
        #expect(tree.get(2)?.parent == 3)
    }

    /// A layer whose backdrop blurs more or less is drawn again, and one given
    /// the backdrop it has is not.
    @Test func aBackdropsBlurIsAChange() throws {
        let context = ContextID(raw: 1)
        func backdrop(_ sigma: Float?) -> BackdropAttachment {
            BackdropAttachment(
                materialRole: .default, clearBlurSigma: sigma, blendingMode: .withinWindow,
                state: .active, appearance: .auto, emphasized: false, mask: .none,
                shape: .rect((0, 0, 40, 30)))
        }
        for (after, isChange) in [(Float(4), false), (6, true), (nil, true)] {
            var tree = LayerTree()
            var setup = Transaction(contextId: context)
            var layer = LayerCreated(nodeId: 1, kind: .container)
            layer.backdropAttachment = backdrop(4)
            setup.created.append(layer)
            #expect(TransactionApplier.apply(setup, to: &tree).succeeded)
            try #require(tree.get(1)?.damage.flags.property == false)

            var update = LayerPropertyUpdate(nodeId: 1)
            update.backdropAttachment = .some(backdrop(after))
            var transaction = Transaction(contextId: context)
            transaction.propertyUpdates = [update]
            #expect(TransactionApplier.apply(transaction, to: &tree).succeeded)
            #expect(tree.get(1)?.damage.flags.property == isChange)
        }
    }
}
