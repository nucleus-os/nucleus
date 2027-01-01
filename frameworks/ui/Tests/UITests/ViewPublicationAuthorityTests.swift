import RenderHost
import RenderModel
import UIEmbedder
import UITestSupport
import Testing

@testable import Layers
@testable import BitmeadowUI

@MainActor
private final class ApplyingCommitSink: CommitSink {
    var resourceHostHandle: UInt64 { 0 }
    let runtimeHost = LayerRuntimeHost.inMemory()
    private(set) var transactions: [LayerTransactionBatch] = []
    private(set) var tree = LayerTree()
    var onAccept: (() -> Void)?
    var rejectsCommits = false
    var invalidatesLastUpdate = false
    private(set) var rejectedCommitCount = 0

    func commit(_ transaction: LayerTransactionBatch) throws(LayerError) {
        if rejectsCommits {
            rejectedCommitCount += 1
            throw .backendFailure(detail: "injected publication failure")
        }
        var lowered = RenderTransactionLowering.lower(transaction)
        if invalidatesLastUpdate {
            lowered.propertyUpdates.append(.init(nodeId: .max))
        }
        switch TransactionApplier.apply(lowered, to: &tree) {
        case .success:
            transactions.append(transaction)
            onAccept?()
        case .failure(let error):
            throw .backendFailure(detail: "render-model rejection: \(error)")
        }
    }
}

@MainActor
private final class DamagePaintView: View {
    var color = Palette.standard(for: .light).error

    override func draw(in context: GraphicsContext) {
        context.fillColor = color
        context.fill(bounds)
    }
}

@MainActor
/// Release structural gate. Bounds are counts of semantic and visual work, so
/// they are independent of processor speed and scheduler timing.
@Suite(.uiContext) struct BitmeadowFoundationPublicationStressTests {
    private func makeContext(
        id: UInt32,
        sink: ApplyingCommitSink
    ) throws -> Context {
        try Context(id: Layers.ContextID(rawValue: id), commitSink: sink)
    }

    private func makePaintedTree() -> (root: View, child: Label) {
        let root = View()
        root.frame = Rect(x: 4, y: 6, width: 200, height: 100)
        root.backgroundColor = Color(0.1, 0.2, 0.3, 1)
        let child = Label("publication")
        child.frame = Rect(x: 12, y: 14, width: 90, height: 24)
        root.addSubview(child)
        return (root, child)
    }

    @Test func firstPublicationAppliesToTheRealRetainedTree() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_101, sink: sink)
        let tree = makePaintedTree()
        let publisher = ViewLayerPublisher(context: context)

        let published = try publisher.publish(roots: [tree.root])

        let transaction = try #require(sink.transactions.first)
        #expect(!transaction.created.isEmpty)
        #expect(
            transaction.inserted.allSatisfy { insertion in
                transaction.created.contains { $0.0 == insertion.layer }
                    && (insertion.parent == nil
                        || transaction.created.contains { $0.0 == insertion.parent })
            })
        #expect(
            transaction.propertyUpdates.allSatisfy { update in
                transaction.created.contains { $0.0 == update.layer }
            })
        #expect(sink.tree.get(published[0].rootLayerID) != nil)
    }

    @Test func hiddenFirstPublicationAndUnhideRestoreSemanticOpacity() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_111, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let view = View()
        view.alphaValue = 0.65
        view.isHidden = true

        let first = try publisher.publish(roots: [view])
        let layerID = first[0].rootLayerID
        #expect(sink.tree.get(layerID)?.model.properties.opacity == 0)

        view.isHidden = false
        _ = try publisher.publish(roots: [view])
        #expect(sink.tree.get(layerID)?.model.properties.opacity == 0.65)
    }

    @Test func semanticMutationDoesNotTouchTheVisualSinkBeforePublication() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_102, sink: sink)
        let uiContext = UIContext(
            services: .inMemory(),
            runtimeHost: context.runtimeHost)

        let root = Application.withContexts(
            uiContext: uiContext,
            visualContext: context
        ) {
            let root = View()
            root.frame = Rect(x: 1, y: 2, width: 30, height: 40)
            root.alphaValue = 0.5
            root.isHidden = true
            root.addSubview(View())
            return root
        }

        #expect(root.uiContext === uiContext)
        #expect(sink.transactions.isEmpty)
        #expect(context.layers.isEmpty)
    }

    @Test func removingTheOldRootKeepsATransferredBranch() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_127, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let old = View()
        let target = View()
        let branch = makePaintedTree()
        old.addSubview(branch.root)
        _ = try publisher.publish(roots: [old, target])
        let removed = try #require(publisher.visualLayer(for: old))
        let parent = try #require(publisher.visualLayer(for: target))
        let moved = try #require(publisher.visualLayer(for: branch.root))
        let leaf = try #require(publisher.visualLayer(for: branch.child))
        let paints = publisher.retainedPaintRegistrationCount
        target.addSubview(branch.root)
        _ = try publisher.publish(roots: [target])
        #expect(sink.transactions.last?.removed == [removed.id])
        #expect(publisher.visualLayer(for: branch.root) === moved)
        #expect(publisher.visualLayer(for: branch.child) === leaf)
        #expect(sink.tree.get(moved.id.rawValue)?.parent == parent.id.rawValue)
        #expect(sink.tree.get(leaf.id.rawValue)?.parent == moved.id.rawValue)
        #expect(publisher.retainedPaintRegistrationCount == paints)
        _ = try publisher.publish(roots: [target])
        #expect(publisher.lastMetrics.commits == 0)
    }

    @Test func reparentingPreservesVisualIdentityAndRegisteredContent() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_103, sink: sink)
        let root = View()
        let left = View()
        let right = View()
        let label = Label("retained")
        root.addSubview(left)
        root.addSubview(right)
        left.addSubview(label)
        let publisher = ViewLayerPublisher(context: context)

        _ = try publisher.publish(roots: [root])
        let originalLayer = try #require(publisher.visualLayer(for: label))
        let originalContent = originalLayer.descriptor.initialContent
        let transactionCount = sink.transactions.count

        right.addSubview(label)
        _ = try publisher.publish(roots: [root])

        let retainedLayer = try #require(publisher.visualLayer(for: label))
        let rightLayer = try #require(publisher.visualLayer(for: right))
        #expect(retainedLayer === originalLayer)
        #expect(retainedLayer.id == originalLayer.id)
        #expect(retainedLayer.descriptor.initialContent == originalContent)
        #expect(sink.transactions.count == transactionCount + 1)
        let reparent = try #require(sink.transactions.last)
        #expect(
            reparent.inserted.contains {
                $0.layer == retainedLayer.id && $0.parent == rightLayer.id
            })
        #expect(
            !reparent.propertyUpdates.contains {
                $0.layer == retainedLayer.id && $0.properties.content != nil
            })
    }

    @Test func hideShowRetainsLayerContentAndAnimationState() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_104, sink: sink)
        let label = Label("persistent")
        label.frame = Rect(x: 0, y: 0, width: 100, height: 24)
        label.animate(.opacity, from: 0, to: 1)
        let publisher = ViewLayerPublisher(context: context)

        _ = try publisher.publish(roots: [label])
        let layer = try #require(publisher.visualLayer(for: label))
        let content = layer.descriptor.initialContent

        label.isHidden = true
        _ = try publisher.publish(roots: [label])
        let hideTransaction = try #require(sink.transactions.last)
        #expect(
            hideTransaction.propertyUpdates.contains {
                $0.layer == layer.id && $0.properties.opacity == 0
            })
        #expect(hideTransaction.removed.isEmpty)
        #expect(hideTransaction.animationsRemoved.isEmpty)

        label.isHidden = false
        _ = try publisher.publish(roots: [label])
        let shownLayer = try #require(publisher.visualLayer(for: label))
        let showTransaction = try #require(sink.transactions.last)
        #expect(shownLayer === layer)
        #expect(shownLayer.descriptor.initialContent == content)
        #expect(
            showTransaction.propertyUpdates.contains {
                $0.layer == layer.id && $0.properties.opacity == 1
            })
        #expect(showTransaction.removed.isEmpty)
        #expect(showTransaction.animationsRemoved.isEmpty)
    }

    @Test func removingASubtreeRemovesEveryVisualLayerExactlyOnce() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_105, sink: sink)
        let root = View()
        let branch = View()
        let leaf = Label("leaf")
        root.addSubview(branch)
        branch.addSubview(leaf)
        let publisher = ViewLayerPublisher(context: context)

        _ = try publisher.publish(roots: [root])
        let branchID = try #require(publisher.visualLayer(for: branch)?.id)
        let leafID = try #require(publisher.visualLayer(for: leaf)?.id)

        branch.removeFromSuperview()
        _ = try publisher.publish(roots: [root])

        let removal = try #require(sink.transactions.last)
        #expect(removal.removed == [leafID, branchID])
        #expect(Set(removal.removed).count == 2)
        #expect(publisher.visualLayer(for: branch) == nil)
        #expect(publisher.visualLayer(for: leaf) == nil)
        #expect(context.layers[branchID] == nil)
        #expect(context.layers[leafID] == nil)
    }

    @Test func cleanPublicationEmitsNoTransaction() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_106, sink: sink)
        let tree = makePaintedTree()
        let publisher = ViewLayerPublisher(context: context)

        _ = try publisher.publish(roots: [tree.root])
        let transactionCount = sink.transactions.count
        _ = try publisher.publish(roots: [tree.root])

        #expect(sink.transactions.count == transactionCount)
    }

    @Test func retainedReorderPublishesConcurrentPropertyAndDescendantChanges() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_114, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let moved = View()
        let clean = View()
        let branch = View()
        let leaf = View()
        branch.addSubview(leaf)
        root.addSubview(moved)
        root.addSubview(clean)
        root.addSubview(branch)
        _ = try publisher.publish(roots: [root])
        let original = try #require(publisher.visualLayer(for: moved))
        let descendant = try #require(publisher.visualLayer(for: leaf))

        root.addSubview(moved)
        moved.alphaValue = 0.5
        leaf.alphaValue = 0.25
        _ = try publisher.publish(roots: [root])

        assertPublishedTopology(
            root: root, allViews: [root, moved, clean, branch, leaf],
            publisher: publisher, tree: sink.tree, step: 1)
        #expect(publisher.visualLayer(for: moved) === original)
        #expect(sink.tree.get(original.id.rawValue)?.model.properties.opacity == 0.5)
        #expect(sink.tree.get(descendant.id.rawValue)?.model.properties.opacity == 0.25)
        #expect(publisher.lastMetrics.snapshotsAuthored == 3)
        #expect(publisher.lastMetrics.layersReparented == 1)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.commits == 0)
    }

    @Test func deepTreePublicationUsesFlatTraversalAndLocalizedWork() throws {
        let context = Application.makeInMemoryVisualContext()
        let publisher = ViewLayerPublisher(context: context)
        var root = View()
        let leaf = root
        let nodeCount = 4_096
        for _ in 1..<nodeCount {
            let parent = View()
            parent.addSubview(root)
            root = parent
        }

        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.nodesVisited == UInt64(nodeCount))
        #expect(publisher.lastMetrics.snapshotsAuthored == UInt64(nodeCount))

        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.nodesVisited == 1)
        #expect(publisher.lastMetrics.cleanSubtreesSkipped == 1)
        #expect(publisher.lastMetrics.commits == 0)

        leaf.alphaValue = 0.5
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.nodesVisited == UInt64(nodeCount))
        #expect(publisher.lastMetrics.snapshotsAuthored == 1)
        #expect(publisher.lastMetrics.propertyUpdates == 1)
        #expect(publisher.lastMetrics.commits == 1)
    }

    @Test func oneLeafMutationVisitsOnlyRootAndLeafInSmallAndLargeTrees() throws {
        for nodeCount in [8, 4_096] {
            let context = Application.makeInMemoryVisualContext()
            let publisher = ViewLayerPublisher(context: context)
            let root = View()
            var target: View?
            for index in 0..<nodeCount {
                let child = View()
                root.addSubview(child)
                if index == nodeCount / 2 {
                    target = child
                }
            }
            _ = try publisher.publish(roots: [root])

            target?.alphaValue = 0.25
            _ = try publisher.publish(roots: [root])

            #expect(publisher.lastMetrics.nodesVisited == 2)
            #expect(publisher.lastMetrics.snapshotsAuthored == 1)
            #expect(publisher.lastMetrics.propertyUpdates == 1)
            #expect(publisher.lastMetrics.cacheUpserts == 2)
            #expect(publisher.lastMetrics.cacheRemovals == 0)
            #expect(publisher.lastMetrics.commits == 1)
        }
    }

    @Test func localDisplayInvalidationsReachTheContentUpdate() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_113, sink: sink)
        let view = DamagePaintView()
        view.frame = Rect(x: 0, y: 0, width: 100, height: 80)
        let publisher = ViewLayerPublisher(context: context)
        _ = try publisher.publish(roots: [view])

        view.color = Palette.standard(for: .dark).primary
        view.setNeedsDisplay(Rect(x: 10, y: 12, width: 20, height: 16))
        _ = try publisher.publish(roots: [view])

        let batch = try #require(sink.transactions.last)
        #expect(batch.propertyUpdates.isEmpty)
        #expect(batch.paintReplacements.count == 1)
        let update = try #require(batch.paintReplacements.first)
        #expect(update.damage == GeometryRect(x: 10, y: 12, width: 20, height: 16))
        #expect(
            sink.tree.get(update.layer.rawValue)?.content == .paint(.init(raw: update.paint.handle))
        )
        #expect(publisher.lastMetrics.localizedPaintUpdates == 1)
        #expect(publisher.lastMetrics.damageRegions == 1)
    }

    @Test func partialDamageRequiresTheAcceptedBaseRecording() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_125, sink: sink)
        let view = DamagePaintView()
        view.frame = Rect(width: 100, height: 80)
        let publisher = ViewLayerPublisher(context: context)
        _ = try publisher.publish(roots: [view])
        let layer = try #require(publisher.visualLayer(for: view))
        let held = sink.tree
        let accepted = try #require(held.get(layer.id.rawValue)?.content)

        view.color = Color(1, 0, 0, 1)
        view.setNeedsDisplay(Rect(x: 1, y: 2, width: 10, height: 10))
        sink.rejectsCommits = true
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [view]) }
        sink.rejectsCommits = false
        #expect(publisher.retainedPaintRegistrationCount == 1)
        #expect(sink.transactions.count == 1)
        #expect(sink.tree.get(layer.id.rawValue)?.content == accepted)

        view.color = Color(0, 1, 0, 1)
        view.setNeedsDisplay(Rect(x: 51, y: 32, width: 10, height: 10))
        _ = try publisher.publish(roots: [view])
        let update = try #require(sink.transactions.last?.paintReplacements.first)
        #expect(update.damage == nil)
        #expect(layer.descriptor.initialContent == .paint(update.paint))
        #expect(publisher.lastMetrics.fullPaintUpdates == 1)
        #expect(publisher.retainedPaintRegistrationCount == 1)
        #expect(held.get(layer.id.rawValue)?.content == accepted)
        #expect(sink.tree.get(layer.id.rawValue)?.content != accepted)

        view.color = Color(0, 0, 1, 1)
        view.setNeedsDisplay(Rect(x: 16, y: 32, width: 10, height: 10))
        _ = try publisher.publish(roots: [view])
        let next = try #require(sink.transactions.last?.paintReplacements.first)
        #expect(next.damage == GeometryRect(x: 16, y: 32, width: 10, height: 10))
        _ = try publisher.publish(roots: [view])
        #expect(publisher.lastMetrics.commits == 0)
    }

    @Test func removingALargeBranchReleasesPublicationStorage() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_126, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let branch = View()
        root.addSubview(branch)
        for index in 1...1024 {
            let leaf = DamagePaintView()
            leaf.frame = Rect(width: Double(index), height: 4)
            branch.addSubview(leaf)
        }
        sink.rejectsCommits = true
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
        sink.rejectsCommits = false
        #expect(context.layers.isEmpty && context.layers.capacity < 1024)
        _ = try publisher.publish(roots: [root])
        let accepted = publisher.visualLayer(for: root)
        #expect(publisher.retainedPaintRegistrationCount == 1024)
        #expect(publisher.visualLayers.count == 1026)
        branch.removeFromSuperview()
        _ = try publisher.publish(roots: [root])
        #expect(publisher.visualLayer(for: root) === accepted)
        #expect(publisher.publishedVisualLayerCount == 1)
        #expect(publisher.retainedPaintRegistrationCount == 0)
        #expect(publisher.visualLayers.capacity < 1024)
        #expect(publisher.paintCache.capacity < 1024)
        #expect(context.layers.capacity < 1024)
    }

    @Test func committedFramesReachEveryLayerBeforeTheCleanPass() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_118, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View(flow: .row, alignment: .start)
        root.frame = Rect(width: 4096, height: 48)
        let items = (0..<256).map { _ in View() }
        for view in items {
            view.layoutStyle.width = .points(12)
            view.layoutStyle.height = .points(16)
        }
        root.replaceArrangedSubviews(with: items)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.snapshotsAuthored == 257)
        let layers = items.map { publisher.visualLayer(for: $0) }
        items[0].layoutStyle.width = .points(13.5)
        root.layoutIfNeeded()
        let committed = items.map(\.frame)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.snapshotsAuthored == 1)
        #expect(publisher.lastMetrics.translationsAuthored == 255)
        #expect(publisher.lastMetrics.registrationsCreated == 0)
        #expect(publisher.lastMetrics.layersReparented == 0)
        let transaction = try #require(sink.transactions.last)
        #expect(transaction.propertyUpdates.map(\.layer) == layers.compactMap { $0?.id })
        for (index, view) in items.enumerated() {
            let layer = try #require(publisher.visualLayer(for: view))
            #expect(layer === layers[index])
            let properties = try #require(sink.tree.get(layer.id.rawValue)?.model.properties)
            #expect(properties.position.x == Float(committed[index].x))
            #expect(properties.bounds.w == Float(committed[index].width))
            #expect(layer.frame == committed[index])
            #expect(layer.frame.x == (index == 0 ? 0 : Double(index) * 12 + 1.5))
        }
        let count = sink.transactions.count
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.snapshotsAuthored == 0)
        #expect(sink.transactions.count == count)
    }

    @Test func publicationInsideArrangementSeesOnlyDeliveredFrames() throws {
        final class Observer: View {
            var received: (() throws -> Void)?
            override func arrange(in rect: Rect) {
                super.arrange(in: rect)
                do { try received?() } catch { Issue.record(error) }
            }
        }
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_121, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View(flow: .row, alignment: .start)
        let observer = Observer()
        let last = DamagePaintView()
        let items: [View] = [View(), View(), observer, last]
        for child in items {
            child.layoutStyle.width = .points(10)
            child.layoutStyle.height = .points(12)
        }
        root.replaceArrangedSubviews(with: items)
        root.arrange(in: Rect(width: 120, height: 20))
        _ = try publisher.publish(roots: [root])
        let count = sink.transactions.count
        observer.received = {
            _ = try publisher.publish(roots: [root])
            #expect(publisher.lastMetrics.translationsAuthored == 2)
            #expect(items.map { publisher.visualLayer(for: $0)?.frame.x } == [0, 11.5, 21.5, 30])
        }
        items[0].layoutStyle.width = .points(11.5)
        root.layoutIfNeeded()
        observer.received = nil
        #expect(sink.transactions.count == count + 1)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.translationsAuthored == 1)
        #expect(publisher.visualLayer(for: last)?.frame.x == 31.5)
        #expect(publisher.lastMetrics.registrationsCreated == 0)
        last.color = Palette.standard(for: .dark).primary
        last.setNeedsDisplay()
        last.frame.x += 1
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.snapshotsAuthored == 1)
        #expect(publisher.lastMetrics.translationsAuthored == 0)
        #expect(publisher.lastMetrics.registrationsCreated == 1)
    }

    @Test func translationsPreservePoliciesClipAndMixedPropertyOrder() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_119, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let clipped = View()
        let scrolling = View()
        let hidden = View()
        for child in [clipped, scrolling, hidden] {
            child.frame = Rect(width: 16, height: 12)
            root.addSubview(child)
        }
        clipped.clipsToBounds = true
        clipped.layerPresentation = ViewLayerPresentation(actionPolicy: .explicit)
        hidden.isHidden = true
        _ = try publisher.publish(roots: [root])
        clipped.frame.origin.x = 1.25
        scrolling.frame.origin.x = 2.5
        scrolling.boundsOrigin.y = 8
        try Transaction.run(in: hidden, configuration: .animated) {
            hidden.frame.origin.x = 3.75
        }
        _ = try publisher.publish(roots: [root])
        let updates = try #require(sink.transactions.last?.propertyUpdates)
        let order = [clipped, scrolling, scrolling, hidden].compactMap {
            publisher.visualLayer(for: $0)?.id
        }
        #expect(updates.map(\.layer) == order)
        #expect(publisher.lastMetrics.translationsAuthored == 2)
        #expect(publisher.lastMetrics.snapshotsAuthored == 1)
        guard updates.count == 4 else { return }
        #expect(updates[0].properties.clip != nil)
        #expect(updates[0].properties.actionPolicy == .explicit)
        #expect(updates[1].properties.position?.x == 2.5)
        #expect(updates[2].properties.scrollOffset?.y == 8)
        #expect(updates[3].properties.actionPolicy == .default)
        #expect(sink.tree.get(updates[3].layer.rawValue)?.model.properties.opacity == 0)

        clipped.frame.size.width = 20
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.snapshotsAuthored == 1)
        #expect(sink.transactions.last?.propertyUpdates.first?.properties.clip != nil)
    }

    @Test func anchoredPlacementAcknowledgesOnlyAcceptedGeometry() throws {
        installTestTextBackend()
        let sink = ApplyingCommitSink()
        let publisher = ViewLayerPublisher(context: try makeContext(id: 8_130, sink: sink))
        let (root, label) = makePaintedTree()
        label.frame.width = 160
        label.clipsToBounds = true
        _ = try publisher.publish(roots: [root])
        let layer = try #require(publisher.visualLayer(for: label))
        let id = layer.id.rawValue
        let before = sink.tree
        label.frame.width = 172
        label.frame = Rect(x: 7.25, y: 9, width: 180, height: 32)
        sink.invalidatesLastUpdate = true
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
        #expect(layer.frame.width == 160)
        #expect(sink.tree.get(id)?.model.properties == before.get(id)?.model.properties)
        sink.invalidatesLastUpdate = false
        sink.onAccept = { label.frame.width = 190 }
        _ = try publisher.publish(roots: [root])
        sink.onAccept = nil
        let batch = try #require(sink.transactions.last)
        #expect(batch.placements.count == 1 && batch.propertyUpdates.isEmpty)
        #expect(layer.frame.width == 180)
        #expect(sink.tree.get(id)?.model.properties.clip?.rect.2 == 180)
        #expect(sink.tree.get(id)?.model.properties.clip?.antiAlias == true)
        var expected = before
        var general = batch
        general.placements = []
        general.propertyUpdates = [
            (
                layer.id,
                publisher.geometryUpdate(
                    frame: layer.frame, clipped: true, policy: .none)
            )
        ]
        try TransactionApplier.apply(RenderTransactionLowering.lower(general), to: &expected).get()
        #expect(expected.get(id)?.model.properties == sink.tree.get(id)?.model.properties)
        var repeated = batch
        repeated.placements.insert(
            .init(layer: layer.id, frame: .zero, clipped: true), at: 0)
        var replay = before
        try TransactionApplier.apply(RenderTransactionLowering.lower(repeated), to: &replay).get()
        #expect(replay.get(id)?.model.properties == expected.get(id)?.model.properties)

        _ = try publisher.publish(roots: [root])
        #expect(layer.frame.width == 190)
        #expect(before.get(id)?.model.properties.bounds.w == 160)
        var invalid = RenderTransactionLowering.lower(batch)
        invalid.removed = [.init(nodeId: id)]
        var copy = before
        #expect(throws: TransactionApplier.ApplyError.self) {
            try TransactionApplier.apply(invalid, to: &copy).get()
        }
        #expect(copy.get(id)?.model.properties == before.get(id)?.model.properties)

        label.text = "changed"
        label.frame.width = 200
        let prior = sink.tree.get(id)?.content
        sink.invalidatesLastUpdate = true
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
        #expect(layer.frame.width == 190)
        #expect(sink.tree.get(id)?.content == prior)
        sink.invalidatesLastUpdate = false
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.snapshotsAuthored == 0)
        #expect(publisher.lastMetrics.placementsAuthored == 1)
        #expect(publisher.lastMetrics.paintReplacements == 1)
        let ink = try #require(sink.transactions.last?.paintReplacements.first)
        #expect(ink.damage == nil)
        #expect(sink.tree.get(id)?.content == .paint(.init(raw: ink.paint.handle)))
        #expect(sink.tree.get(id)?.content != prior)
        #expect(layer.frame.width == 200)
        #expect(sink.tree.get(id)?.model.properties.clip?.rect.2 == 200)
        try Transaction.run(in: label, configuration: .animated) { label.frame.width = 205 }
        _ = try publisher.publish(roots: [root])
        #expect(sink.transactions.last?.propertyUpdates.first?.properties.actionPolicy == .default)
        #expect(publisher.lastMetrics.placementsAuthored == 0)
        let parent = View()
        root.addSubview(parent)
        label.removeFromSuperview()
        parent.addSubview(label)
        label.frame.width = 210
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.placementsAuthored == 0)
        #expect(publisher.visualLayer(for: label) === layer)
        #expect(layer.parent === publisher.visualLayer(for: parent))
        #expect(layer.frame.width == 210)
    }

    @Test func paintAcceptanceAcknowledgesOnlyTheCapturedRevision() throws {
        let sink = ApplyingCommitSink()
        let publisher = ViewLayerPublisher(context: try makeContext(id: 8_126, sink: sink))
        let (root, label) = makePaintedTree()
        _ = try publisher.publish(roots: [root])
        label.text = "second"
        sink.onAccept = {
            label.text = "third"
            LayoutScheduler.run(roots: [root])
        }
        _ = try publisher.publish(roots: [root])
        sink.onAccept = nil
        let second = try #require(sink.transactions.last?.paintReplacements.first)
        _ = try publisher.publish(roots: [root])
        let third = try #require(sink.transactions.last?.paintReplacements.first)
        #expect(second.paint.handle != third.paint.handle)
        #expect(publisher.lastMetrics.paintReplacements == 1)

        // A change that returns to the accepted value still advances
        // generations. The next publication should skip the whole branch.
        label.text = "fourth"
        LayoutScheduler.run(roots: [root])
        label.text = "third"
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.commits == 0)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.nodesVisited == 1)
    }

    @Test func acceptanceLeavesNewerSiblingAndTranslatedFramePending() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_120, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let a = View()
        let b = View()
        root.addSubview(a)
        root.addSubview(b)
        _ = try publisher.publish(roots: [root])
        let layer = try #require(publisher.visualLayer(for: a))
        a.frame.origin.x = 5
        sink.rejectsCommits = true
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
        #expect(layer.frame.x == 0)
        a.frame.origin.x = 6
        sink.rejectsCommits = false
        sink.onAccept = {
            a.frame.origin.x = 7
            b.frame.origin.x = 8
        }
        _ = try publisher.publish(roots: [root])
        sink.onAccept = nil
        #expect(layer.frame.x == 6)
        #expect(publisher.visualLayer(for: b)?.frame.x == 0)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.translationsAuthored == 2)
        #expect(layer.frame.x == 7)
        #expect(publisher.visualLayer(for: b)?.frame.x == 8)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.commits == 0)
    }

    @Test func deliveredRangesMergeWithSparseDamageAndSurviveRejectedPublication() throws {
        final class Member: View {
            var holdsFrame = false
            override func arrange(in rect: Rect) {
                if !holdsFrame { super.arrange(in: rect) }
            }
        }
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_117, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View(flow: .row, alignment: .start)
        root.frame = Rect(x: 0, y: 0, width: 180, height: 32)
        let items = (0..<8).map { _ in Member() }
        for child in items {
            child.layoutStyle.width = .points(16)
            child.layoutStyle.height = .points(12)
            root.addArrangedSubview(child)
        }
        items[6].clipsToBounds = true
        let manual = View()
        root.addSubview(manual)
        _ = try publisher.publish(roots: [root])
        items[4].holdsFrame = true
        items[1].layoutStyle.width = .points(24)
        items[2].alphaValue = 0.5
        items[0].alphaValue = 0.75
        sink.rejectsCommits = true
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
        let last = try #require(publisher.visualLayer(for: items[7]))
        #expect(last.frame == GeometryRect(x: 112, y: 0, width: 16, height: 12))
        sink.rejectsCommits = false
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.nodesVisited == 8)
        #expect(publisher.lastMetrics.snapshotsAuthored == 3)
        #expect(publisher.lastMetrics.translationsAuthored == 4)
        #expect(last.frame == GeometryRect(x: 120, y: 0, width: 16, height: 12))
        #expect(items[4].frame.origin.x == 64)
        #expect(manual.frame == .zero)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.nodesVisited == 1)
        #expect(publisher.lastMetrics.snapshotsAuthored == 0)

        items[1].layoutStyle.width = .points(18)
        root.layoutIfNeeded()
        root.removeArrangedSubview(items[7])
        _ = try publisher.publish(roots: [root])
        #expect(publisher.visualLayer(for: items[7]) == nil)
        let survivor = try #require(publisher.visualLayer(for: items[6]))
        #expect(survivor.frame == GeometryRect(x: 98, y: 0, width: 16, height: 12))
    }

    @Test func rejectedDeliveryRetainsMixedDamageThroughAnotherEdit() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_127, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View(flow: .row, alignment: .start)
        let items = (0..<6).map { _ in View() }
        for child in items {
            child.layoutStyle.width = .points(10)
            child.layoutStyle.height = .points(12)
        }
        root.replaceArrangedSubviews(with: items)
        root.arrange(in: Rect(width: 120, height: 20))
        _ = try publisher.publish(roots: [root])
        let last = try #require(publisher.visualLayer(for: items[5]))
        items[0].layoutStyle.width = .points(11.5)
        items[2].layoutStyle.width = .points(13)
        root.layoutIfNeeded()
        sink.rejectsCommits = true
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
        #expect(last.frame.x == 50 && items[5].frame.x == 54.5)
        items[3].layoutStyle.width = .points(8)
        root.layoutIfNeeded()
        sink.rejectsCommits = false
        _ = try publisher.publish(roots: [root])
        #expect(publisher.visualLayer(for: items[5]) === last)
        #expect(last.frame.x == 52.5)
        for item in items {
            let layer = try #require(publisher.visualLayer(for: item))
            #expect(layer.frame.x == item.frame.x && layer.frame.width == item.frame.width)
        }
    }

    @Test func rejectedPublicationKeepsTheAcceptedCacheAndModel() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_107, sink: sink)
        let tree = makePaintedTree()
        let publisher = ViewLayerPublisher(context: context)

        _ = try publisher.publish(roots: [tree.root])
        let layer = try #require(publisher.visualLayer(for: tree.root))
        let acceptedFrame = layer.frame
        let acceptedLayerCount = context.layers.count
        let acceptedPaintRegistrationCount =
            publisher.retainedPaintRegistrationCount
        let newChild = Label("not accepted")
        tree.root.addSubview(newChild)
        tree.root.frame = Rect(x: 50, y: 60, width: 300, height: 200)

        sink.rejectsCommits = true
        #expect(throws: UIError.self) {
            _ = try publisher.publish(roots: [tree.root])
        }

        #expect(sink.rejectedCommitCount == 1)
        #expect(publisher.visualLayer(for: tree.root) === layer)
        #expect(publisher.visualLayer(for: newChild) == nil)
        #expect(layer.frame == acceptedFrame)
        #expect(context.layers.count == acceptedLayerCount)
        #expect(
            publisher.retainedPaintRegistrationCount
                == acceptedPaintRegistrationCount)

        sink.rejectsCommits = false
        _ = try publisher.publish(roots: [tree.root])
        #expect(publisher.visualLayer(for: newChild) != nil)
        #expect(layer.frame == GeometryRect(x: 50, y: 60, width: 300, height: 200))
    }

    @Test func rejectedMotionFailsOnceAndRetryUsesTheNewerEdit() throws {
        for failValidation in [false, true] {
            let sink = ApplyingCommitSink()
            let context = try makeContext(id: 8_124, sink: sink)
            try Application.withContext(context) {
                let publisher = ViewLayerPublisher(context: context)
                let root = View()
                root.frame = Rect(width: 100, height: 12)
                _ = try publisher.publish(roots: [root])
                let layer = try #require(publisher.visualLayer(for: root))
                let count = context.layers.count
                let held = sink.tree
                let child = View()
                root.addSubview(child)
                var outcomes: [AnimationOutcome] = []
                var successor: AnimationHandle?
                let motion = root.animate(.opacity, from: 1, to: 0.25) { outcome in
                    outcomes.append(outcome)
                    #expect(context.layers.count == count)
                    root.frame.x = 8.5
                    if failValidation {
                        successor = root.animate(.opacity, from: 1, to: 0.75)
                    }
                }
                sink.invalidatesLastUpdate = failValidation
                sink.rejectsCommits = !failValidation
                #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
                sink.invalidatesLastUpdate = false
                sink.rejectsCommits = false
                #expect(motion.outcome == .failed && outcomes == [.failed])
                #expect(publisher.visualLayer(for: child) == nil)
                #expect(context.layers.count == count)
                #expect(sink.tree.get(layer.id.rawValue)?.model.properties.opacity == 1)
                if !failValidation { root.alphaValue = 0.75 }
                _ = try publisher.publish(roots: [root])
                let additions = try #require(sink.transactions.last?.animationsAdded)
                if failValidation {
                    let replacement = try #require(successor)
                    #expect(additions.map { $0.1.id } == [replacement.id])
                    sink.runtimeHost.presentationCompletions.resolve(
                        rawToken: additions.first?.1.completionToken ?? 0, result: .completed)
                    #expect(replacement.outcome == .completed)
                } else {
                    #expect(additions.isEmpty)
                }
                #expect(layer.frame.x == 8.5)
                #expect(sink.tree.get(layer.id.rawValue)?.model.properties.opacity == 0.75)
                #expect(held.get(layer.id.rawValue)?.model.properties.opacity == 1)
                #expect(held.get(layer.id.rawValue)?.children.isEmpty == true)
                #expect(publisher.visualLayer(for: child) != nil)
                _ = try publisher.publish(roots: [root])
                #expect(outcomes == [.failed])
                #expect(publisher.lastMetrics.commits == 0)
            }
        }
    }

    @Test(arguments: [false, true])
    func pacedWindowRejectsBeforeAcknowledgingTheFrame(rejectEarlierCommit: Bool) throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_128, sink: sink)
        try Application.withContext(context) {
            let root = View()
            let window = Window(title: "Rejection")
            window.setContentView(root)
            window.orderFront()
            let scene = WindowScene(
                windows: [window], uiContext: root.uiContext, visualContext: context)
            var requests = 0
            scene.setFrameRequestHandler { requests += 1 }
            _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: 1))
            if rejectEarlierCommit { try context.transaction { _ in } }
            let count = context.layers.count
            let child = View()
            child.frame = Rect(width: 12, height: 8)
            root.addSubview(child)
            let motion = child.animate(.opacity, from: 0, to: 1)

            sink.rejectsCommits = true
            #expect(throws: UIError.self) {
                _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: 2))
            }
            sink.rejectsCommits = false
            #expect(context.layers.count == count)
            #expect(motion.outcome == .failed)
            #expect(!context.hasPendingFrameCommits)
            let before = requests
            try context.transaction { _ in }
            try context.transaction { _ in }
            #expect(requests == before + 1)
            child.frame.x = 1.5
            _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: 3))
            let retry = try #require(sink.transactions.last)
            #expect(retry.created.count == 1)
            #expect(retry.created.first?.1.frame.x == 1.5)
            #expect(retry.animationsAdded.isEmpty)
            let commits = sink.transactions.count
            _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: 4))
            #expect(sink.transactions.count == commits)
            try scene.disconnect()
        }
    }

    @Test func rejectedPublicationFailsScopedCompletion() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_112, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let view = View()
        _ = try publisher.publish(roots: [view])
        var outcomes: [TransactionOutcome] = []
        let handle = try Transaction.run(
            in: view,
            completion: { outcomes.append($0) }
        ) {
            view.alphaValue = 0.5
        }

        sink.rejectsCommits = true
        #expect(throws: UIError.self) {
            _ = try publisher.publish(roots: [view])
        }
        #expect(handle.outcome == .failed)
        #expect(outcomes == [.failed])
        sink.rejectsCommits = false
        try publisher.invalidate()
    }

    @Test func inMemorySinkCompletesAcceptedScopedTransaction() throws {
        let sink = InMemoryCommitSink()
        let context = try Context(
            id: Layers.ContextID(rawValue: 8_113),
            commitSink: sink)
        try Application.withContext(context) {
            let view = View()
            let publisher = ViewLayerPublisher(context: context)
            _ = try publisher.publish(roots: [view])
            var outcomes: [TransactionOutcome] = []
            let handle = try Transaction.run(
                in: view,
                completion: { outcomes.append($0) }
            ) {
                view.alphaValue = 0.5
            }

            _ = try publisher.publish(roots: [view])

            #expect(handle.outcome == .completed)
            #expect(outcomes == [.completed])
        }
    }

    @Test func standaloneAndEmbedderPublicationUseTheSameTopology() throws {
        let standaloneSink = ApplyingCommitSink()
        let embedderSink = ApplyingCommitSink()
        let standaloneContext = try makeContext(id: 8_108, sink: standaloneSink)
        let embedderContext = try makeContext(id: 8_109, sink: embedderSink)
        let standaloneTree = makePaintedTree()
        let embedderTree = makePaintedTree()
        let standalone = ViewLayerPublisher(context: standaloneContext)

        _ = try standalone.publish(roots: [standaloneTree.root])
        let embedded = EmbeddedViewTreePublisher(visualContext: embedderContext)
        _ = try embedded.publish(rootView: embedderTree.root)

        let standaloneTransaction = try #require(standaloneSink.transactions.first)
        let embedderTransaction = try #require(embedderSink.transactions.first)
        #expect(
            standaloneTransaction.created.map { $0.1.kind }
                == embedderTransaction.created.map { $0.1.kind }
        )
        #expect(
            normalizedParents(in: standaloneTransaction)
                == normalizedParents(in: embedderTransaction)
        )
        let standaloneContents = standaloneTransaction.propertyUpdates.map {
            $0.properties.content
        }
        let embedderContents = embedderTransaction.propertyUpdates.map {
            $0.properties.content
        }
        #expect(standaloneContents.count == embedderContents.count)
        #expect(
            zip(standaloneContents, embedderContents).allSatisfy { lhs, rhs in
                switch (lhs, rhs) {
                case (nil, nil), (.some(.none), .some(.none)),
                    (.some(.paint), .some(.paint)),
                    (.some(.external), .some(.external)),
                    (.some(.snapshot), .some(.snapshot)):
                    true
                default:
                    false
                }
            })
    }

    @Test func realApplierSceneLifecyclePreservesTopologyAndReleasesEverything()
        throws
    {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_114, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let left = View()
        let right = View()
        let leaf = DamagePaintView()
        leaf.frame = Rect(x: 2, y: 3, width: 40, height: 30)
        root.addSubview(left)
        root.addSubview(right)
        left.addSubview(leaf)

        _ = try publisher.publish(roots: [root])
        let leafLayer = try #require(publisher.visualLayer(for: leaf))
        let leftLayer = try #require(publisher.visualLayer(for: left))
        #expect(
            sink.tree.get(leafLayer.id.rawValue)?.parent
                == leftLayer.id.rawValue)

        var completion: TransactionOutcome?
        _ = try Transaction.run(
            in: leaf,
            configuration: .animated,
            completion: { completion = $0 }
        ) {
            leaf.frame = Rect(x: 9, y: 10, width: 44, height: 32)
            leaf.alphaValue = 0.75
        }
        _ = try publisher.publish(roots: [root])
        #expect(completion == nil)
        sink.runtimeHost.presentationCompletions.resolve(
            rawToken: sink.transactions.last?.completionToken ?? 0,
            result: .completed)
        #expect(completion == .completed)
        #expect(
            sink.tree.get(leafLayer.id.rawValue)?.model.properties.opacity
                == 0.75)

        leaf.isHidden = true
        _ = try publisher.publish(roots: [root])
        #expect(
            sink.tree.get(leafLayer.id.rawValue)?.model.properties.opacity
                == 0)
        leaf.isHidden = false
        right.addSubview(leaf)
        _ = try publisher.publish(roots: [root])
        let rightLayer = try #require(publisher.visualLayer(for: right))
        #expect(publisher.visualLayer(for: leaf) === leafLayer)
        #expect(
            sink.tree.get(leafLayer.id.rawValue)?.parent
                == rightLayer.id.rawValue)

        try publisher.invalidate()
        #expect(sink.tree.layers.isEmpty)
        #expect(context.layers.isEmpty)
        #expect(publisher.retainedPaintRegistrationCount == 0)
    }

    @Test func randomizedTreeMutationsMatchTheRealRenderTopology() throws {
        let sink = ApplyingCommitSink()
        let context = try makeContext(id: 8_115, sink: sink)
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        var views = [root]
        for _ in 0..<47 {
            views.append(View())
        }
        for index in 1..<views.count {
            views[(index - 1) / 3].addSubview(views[index])
        }
        _ = try publisher.publish(roots: [root])
        var random = DeterministicRandom(seed: 0x4e55_434c_4555_53)

        for step in 0..<240 {
            let view = views[1 + random.index(views.count - 1)]
            switch random.index(5) {
            case 0:
                view.removeFromSuperview()
            case 1:
                let candidates = attachedViews(rootedAt: root).filter {
                    $0 !== view && !isDescendant($0, of: view)
                }
                if !candidates.isEmpty {
                    candidates[random.index(candidates.count)]
                        .addSubview(view)
                }
            case 2:
                view.frame = Rect(
                    x: Double(random.index(80)),
                    y: Double(random.index(80)),
                    width: Double(1 + random.index(120)),
                    height: Double(1 + random.index(120)))
            case 3:
                view.alphaValue = Double(random.index(101)) / 100
            default:
                view.isHidden.toggle()
            }

            _ = try publisher.publish(roots: [root])
            assertPublishedTopology(
                root: root,
                allViews: views,
                publisher: publisher,
                tree: sink.tree,
                step: step)
        }
        try publisher.invalidate()
    }

    private func assertPublishedTopology(
        root: View,
        allViews: [View],
        publisher: ViewLayerPublisher,
        tree: LayerTree,
        step: Int
    ) {
        let attached = attachedViews(rootedAt: root)
        let attachedIDs = Set(attached.map(\.id))
        for view in allViews {
            guard attachedIDs.contains(view.id) else {
                #expect(
                    publisher.visualLayer(for: view) == nil,
                    "detached semantic node retained a visual at step \(step)")
                continue
            }
            guard let layer = publisher.visualLayer(for: view) else {
                Issue.record(
                    "attached semantic node has no visual at step \(step)")
                continue
            }
            let render = tree.get(layer.id.rawValue)
            #expect(render != nil)
            if let parent = view.superview,
                let parentLayer = publisher.visualLayer(for: parent)
            {
                #expect(
                    render?.parent == parentLayer.id.rawValue,
                    "parent mismatch at step \(step)")
            } else {
                #expect(
                    render?.parent == publisher.publishedRootLayer?.id.rawValue,
                    "root mismatch at step \(step)")
            }
            let semanticChildren = view.subviews.compactMap {
                publisher.visualLayer(for: $0)?.id.rawValue
            }
            #expect(
                render?.children.elementsEqual(semanticChildren) == true,
                "sibling order mismatch at step \(step)")
        }
    }

    private func attachedViews(rootedAt root: View) -> [View] {
        var result: [View] = []
        var pending = [root]
        while let view = pending.popLast() {
            result.append(view)
            pending.append(contentsOf: view.subviews.reversed())
        }
        return result
    }

    private func isDescendant(_ candidate: View, of ancestor: View) -> Bool {
        var current: View? = candidate
        while let view = current {
            if view === ancestor { return true }
            current = view.superview
        }
        return false
    }

    private func normalizedParents(
        in transaction: LayerTransactionBatch
    ) -> [Int?] {
        let indices = Dictionary(
            uniqueKeysWithValues:
                transaction.created.enumerated().map { ($0.element.0, $0.offset) })
        return transaction.inserted.map { insertion in
            insertion.parent.flatMap { indices[$0] }
        }
    }
}

private struct DeterministicRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func index(_ upperBound: Int) -> Int {
        precondition(upperBound > 0)
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(state % UInt64(upperBound))
    }
}
