import AppHostBundle
import Layers
import MutationScenes
import NucleusUI
import RenderHost
import RenderModel
import Testing
import TextBackend

/// Hold one display list across the whole run. Build the other from
/// the last value of every label, with a fresh publisher and no output
/// history. Share neither the resource registry nor text layouts.
@MainActor
package enum TablePixels {
    package static let side = 2880

    @MainActor private final class Scene {
        let root = View()
        let table: LabelTable
        let mark = View()

        init(_ step: Int) {
            let extent = Double(side) / 2
            table = LabelTable(at: step)
            root.frame = Rect(width: extent, height: extent)
            table.frame = root.bounds
            root.backgroundColor = Color(0.09, 0.09, 0.10, 1)
            mark.backgroundColor = Color(0.42, 0.43, 0.46, 1)
            root.addSubview(table)
            root.addSubview(mark)
            placeMark(step)
        }

        func placeMark(_ step: Int) {
            let width = root.bounds.size.width / 360
            mark.frame = Rect(
                x: Double(step) * width, y: root.bounds.size.height - 4, width: width, height: 4)
        }
    }

    private static func withUI<R>(
        _ renderer: any GPUViewTestRenderer, _ body: (Layers.Context) throws -> R
    ) throws -> R {
        let store = renderer.store
        let resources = store.resourceHost
        let bundle = NucleusAppHostBundle(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        let context = try Layers.Context(id: .compositor, commitSink: sink)
        let services = UIHostServices.inMemory()
        try #require(SkiaTextLayoutBackend.install(in: services.textSystem))
        let ui = UIContext(
            services: services, resourceHostHandle: context.commitSink.resourceHostHandle,
            runtimeHost: context.runtimeHost)
        return try Application.withContexts(uiContext: ui, visualContext: context) {
            try body(context)
        }
    }

    package static func compare<R: GPUViewTestRenderer>(
        make: () throws -> R, detach: (R) -> Void
    ) throws {
        let live = try make()
        defer { live.shutDown() }
        let reference = try make()
        defer { reference.shutDown() }
        live.attachOutput()
        try withUI(live) { context in
            let scene = Scene(0)
            let publisher = ViewLayerPublisher(context: context)
            _ = try publisher.publish(roots: [scene.root])
            var previous = try live.capture()
            for step in 1...LabelTable.warm {
                scene.table.advance(to: step)
                scene.placeMark(step)
                _ = try publisher.publish(roots: [scene.root])
                previous = try live.capture()
            }
            let text = scene.root.uiContext.services.textSystem
            let before = text.layoutCreationCount
            var hits: UInt64 = 0
            var registered: UInt64 = 0
            for step in (LabelTable.warm + 1)...LabelTable.last {
                scene.table.advance(to: step)
                scene.placeMark(step)
                _ = try publisher.publish(roots: [scene.root])
                let pixels = try live.capture()
                try #require(pixels.reusedPlan == true, "no retained plan at step \(step)")
                hits += publisher.lastMetrics.contentCacheHits
                registered += publisher.lastMetrics.contentRegistrations
                let advanced = !previous.bytes.elementsEqual(pixels.bytes)
                try #require(advanced, "unchanged table at step \(step)")
                previous = pixels
                reference.attachOutput()
                let expected = try withUI(reference) { fresh in
                    let oracle = ViewLayerPublisher(context: fresh)
                    let root = Scene(step)
                    _ = try oracle.publish(roots: [root.root])
                    let result = try reference.capture()
                    try oracle.invalidate()
                    return result
                }
                detach(reference)
                try #require(
                    expected.reusedPlan == false, "reference retained a plan at step \(step)")
                let equal = pixels.bytes.elementsEqual(expected.bytes)
                try #require(equal, "table differs from a fresh scene at step \(step)")
            }
            let creations = text.layoutCreationCount - before
            print("Table layouts=\(creations) registered=\(registered) shared=\(hits)")
            try publisher.invalidate()
        }
    }
}
