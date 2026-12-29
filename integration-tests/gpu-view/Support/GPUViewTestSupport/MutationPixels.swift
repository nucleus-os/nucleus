import AppHostBundle
import FramePlanning
import Layers
import MutationScenes
import NucleusUI
import RenderHost
import RenderModel
import Testing
import TextBackend

/// Compare each step with an independent layout and a cold GPU output.
/// Keep the extra compilation and all readback out of the display trial.
@MainActor
package enum MutationPixels {
    package static let pixelSide = Int(2 * MutationList.extent)
    private struct Sample {
        let pixels: GPUViewTestPixels
        let geometry: [Rect]
    }

    private static let changes: [MutationList.Change] = [.text, .wrap, .move, .text, .wrap, .move]

    // Move rows across both clip edges in both directions. Include a text
    // change at the edge and a wider sweep across several rows.
    private static let offsets = [12, 13, 14, 15, 31, 90, 31, 15, 14, 13, 12, 0]
    private static let scrollChanges: [MutationList.Change] = offsets.indices.map {
        $0 == 1 || $0 == 7 ? .text : .move
    }

    package static func compare<R: GPUViewTestRenderer>(
        verify: (R) -> Void = { _ in }, _ make: () throws -> R
    ) throws {
        for (side, rows, glass) in [
            (10, 4, true), (100, 4, true), (10, 10, true), (10, 4, false), (10, 24, true),
        ] {
            let renderer = try make()
            let scrolling = rows == 24
            let steps = scrolling ? scrollChanges : changes
            let path = try draw(
                renderer, side: side, rows: rows, glass: glass, state: .init(), steps: steps,
                offset: scrolling ? 0 : nil)
            verify(renderer)
            var state = MutationList.State()
            for (index, change) in steps.enumerated() {
                let sample = path[index]
                state.apply(change)
                let fresh = try draw(
                    make(), side: side, rows: rows, glass: glass, state: state, steps: [],
                    offset: scrolling ? offsets[index] : nil)
                let reference = try #require(fresh.first)
                #expect(sample.geometry == reference.geometry)
                #expect(
                    sample.pixels.bytes.elementsEqual(reference.pixels.bytes),
                    "\(side)x\(side) rows=\(rows) glass=\(glass) \(change.rawValue)")
            }
        }
    }

    private static func draw(
        _ renderer: any GPUViewTestRenderer, side: Int, rows: Int, glass: Bool,
        state: MutationList.State,
        steps: [MutationList.Change], offset: Int?
    ) throws -> [Sample] {
        defer { renderer.shutDown() }
        renderer.attachOutput()
        let store = renderer.store
        let resources = store.resourceHost
        let baseline = resources.paintContents.count
        let bundle = NucleusAppHostBundle(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        let context = try Layers.Context(id: .compositor, commitSink: sink)
        let services = UIHostServices.inMemory()
        try #require(SkiaTextLayoutBackend.install(in: services.textSystem))
        let ui = UIContext(
            services: services, resourceHostHandle: context.commitSink.resourceHostHandle,
            runtimeHost: context.runtimeHost)
        let samples = try Application.withContexts(uiContext: ui, visualContext: context) {
            let publisher = ViewLayerPublisher(context: context)
            let root = MutationList(
                side: side, count: rows, state: state, glass: glass, scrolling: offset != nil)
            _ = try publisher.publish(roots: [root])
            if let offset {
                #expect(root.scroll(step: offset))
                _ = try publisher.publish(roots: [root])
            }
            // Publish a copy so only the real renderer drains the store's damage.
            var publication = RenderPublication()
            var tree = store.snapshot()
            let compiler = CompiledScene()
            let initial = publication.publish(&tree, revision: store.revision)
            compiler.update(initial, paints: resources.paintContents)
            var before = try renderer.capture()
            store.markPresented()
            #expect(before.bytes.count == pixelSide * pixelSide * 4)
            var results: [Sample] = []
            if steps.isEmpty { results.append(Sample(pixels: before, geometry: root.geometry)) }

            let size = UInt32(pixelSide)
            let target = RenderTargetAssembly.make(
                .init(
                    outputId: 1,
                    logicalRect: .init(width: MutationList.extent, height: MutationList.extent),
                    pixelSize: .init(width: size, height: size), fractionalScale: 2))
            let frame = FrameInfo(outputId: 1, width: size, height: size)
            func prepare(_ snapshot: RenderSnapshot, over previous: FramePlan?) -> FramePlan {
                compiler.view.plan(
                    for: snapshot, previous: previous, damage: snapshot.damage,
                    target: target, frame: frame, rootContexts: [compositorContextId],
                    rootLayerIDs: nil, lockContexts: nil, retain: true, sampleTime: nil)
            }
            var previous = prepare(initial, over: nil)
            for (index, change) in steps.enumerated() {
                let held = compiler.view
                let revision = store.revision
                let old = store.snapshot()
                if offset != nil { #expect(root.scroll(step: offsets[index])) }
                root.apply(change)
                if change == .text {
                    let registered = resources.paintContents.count
                    let absent = context.makeLayer()
                    #expect(throws: UIError.self) {
                        _ = try publisher.publish(roots: [root], rootParent: absent)
                    }
                    context.layers[absent.id] = nil
                    #expect(store.revision == revision)
                    #expect(resources.paintContents.count == registered)
                }
                _ = try publisher.publish(roots: [root])
                #expect(publisher.lastMetrics.commits == 1)
                #expect(store.revision == revision + 1)
                tree = store.snapshot()
                let copies = try #require(tree.layers.detachedStorage(from: old.layers))
                let snapshot = publication.publish(&tree, revision: store.revision)
                let compiled = compiler.update(snapshot, paints: resources.paintContents)
                let plan = prepare(snapshot, over: previous)
                let fresh = PresentationWalk.buildFramePlan(
                    tree: tree, damage: snapshot.damage, target: target, frame: frame)
                print(
                    "step=\(change) previous=\(previous.reusable) reused=\(plan.reused) \(plan.work)"
                )
                #expect(plan.reused)
                #expect(plan.work.lowered <= rows + 1)
                let repair = plan.damage(
                    from: previous, preservesContents: true,
                    kept: .init(), cursorDamage: [])
                let reference = fresh.damage(since: previous.drawn, preservesContents: true)
                #expect(
                    repair.repair == reference.repair && repair.presented == reference.presented)
                #expect(plan.drawn == fresh.drawn)
                #expect(plan.resourceSummary.backdrops == fresh.resourceSummary.backdrops)
                #expect(
                    plan.resourceSummary.textureReferences
                        == fresh.resourceSummary.textureReferences)
                #expect(held.buildFramePlan(target: target, frame: frame).drawn == previous.drawn)
                previous = plan
                if glass {
                    let filter = try #require(plan.resourceSummary.backdrops.first)
                    #expect(filter.reads.x + filter.reads.width <= Int32(2 * MutationList.gridX))
                } else {
                    #expect(plan.resourceSummary.backdrops.isEmpty)
                }
                print(
                    "grid=\(side) rows=\(rows) \(change.rawValue) compiled=\(compiled) "
                        + "detached_pages=\(copies.pages) records=\(copies.records) bytes=\(copies.bytes)"
                )
                let after = try renderer.capture()
                store.markPresented()
                let changed = !before.bytes.elementsEqual(after.bytes)
                #expect(changed, "\(change.rawValue)")
                results.append(Sample(pixels: after, geometry: root.geometry))
                before = after
            }
            root.apply(.idle)
            _ = try publisher.publish(roots: [root])
            #expect(publisher.lastMetrics.commits == 0)
            try publisher.invalidate()
            return results
        }
        #expect(context.layers.isEmpty)
        #expect(store.tree.layers.count == 0)
        _ = try renderer.capture()
        store.markPresented()
        while store.reclaimSnapshots() > 0 {}
        #expect(resources.paintContents.count == baseline)
        return samples
    }
}
