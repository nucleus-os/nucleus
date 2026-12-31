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
    package static let side = 1440

    @MainActor private final class Scene {
        let root = View()
        let table: LabelTable
        let mark = View()

        init(_ step: Int) {
            let extent = Double(side)
            table = LabelTable(at: step)
            root.frame = Rect(width: extent, height: extent)
            // Shared labels snap to two different pixel widths at both 1× and 2×.
            table.frame = Rect(width: extent - 2, height: extent)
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

    nonisolated package static let textScales = [
        1.0, 1.2, 1.25, 4.0 / 3, 1.5, 1.75, 2, 2.625, 3, 3.5, 4,
    ]

    /// Force isolation with a corner mask outside the ink. Include touching
    /// glyphs, marks, fallback fonts and glyphs with intrinsic color.
    package static func compareText<R: GPUViewTestRenderer>(
        scale: Double, make: () throws -> R
    ) throws {
        for repeated in [false, true] {
            try compareText(scale: scale, repeated: repeated, make: make)
        }
    }

    private static func compareText<R: GPUViewTestRenderer>(
        scale: Double, repeated: Bool, make: () throws -> R
    ) throws {
        let samples =
            repeated
            ? [
                "iiiiiiiiiiiiii", "jjjjjjjjjjjj", "llllllllllllll", "oooooooooo",
                "WWWWWW", "0000000000", "nnnnnnnnnn", "rrrrrrrrrrrrrr",
                "mmmmmmm", "AAAAAAAAA", "iiiiiaiiiiiii", "iiiiibiiiiiii",
            ]
            : [
                "0123456789", "WAVY office fi", "Italic fj", "e\u{301} a\u{308}", "سَلَام",
                "שָׁלוֹם", "重叠", "🙂", "A👩‍🔬B", "jÁfÅ", "fꜛg", "///---",
            ]
        func rendered(isolated: Bool) throws -> GPUViewTestPixels {
            let renderer = try make()
            defer { renderer.shutDown() }
            renderer.attachOutput()
            return try withUI(renderer) { context in
                let root = View()
                root.frame = Rect(width: 512, height: 512)
                root.backgroundColor = Color(0.24, 0.18, 0.51, 1)
                for (row, text) in samples.enumerated() {
                    for col in 0..<2 {
                        let label = Label(text)
                        // At 4×, include both page-sized and standalone labels.
                        label.frame = Rect(
                            x: Double(col * 256), y: Double(row * 42),
                            width: row == 0 || repeated ? 176 : 256, height: 42)
                        label.fontSize = col == 0 ? 13 : 27
                        label.textColor = col == 0 ? Color(0.82, 0.54, 0.65, 1) : Color(1, 1, 1, 1)
                        if isolated { label.cornerRadius = 0.5 }
                        if repeated {
                            // Interleave disjoint backgrounds with the ink. The
                            // isolated reference must agree after batching.
                            let tile = View()
                            tile.frame = label.frame
                            tile.backgroundColor = Color(0.1, 0.3, 0.6, 0.5)
                            root.addSubview(tile)
                        }
                        root.addSubview(label)
                    }
                }
                let publisher = ViewLayerPublisher(context: context)
                _ = try publisher.publish(roots: [root])
                let pixels = try renderer.capture()
                try publisher.invalidate()
                return pixels
            }
        }
        let actual = try rendered(isolated: false)
        let expected = try rendered(isolated: true)
        try #require(actual.glyphs > 0 && actual.glyphMisses > 0 && expected.glyphs == 0)
        if repeated {
            #expect(actual.glyphMisses * 2 < actual.glyphs)
        }
        try #require(actual.bytes.count == expected.bytes.count)
        for row in samples.indices {
            let stride = actual.width * 4
            let start = Int(Double(row * 42) * scale) * stride
            let end = Int(Double((row + 1) * 42) * scale) * stride
            let range = start..<(row == samples.count - 1 ? actual.bytes.count : end)
            let matches = actual.bytes[range].elementsEqual(expected.bytes[range])
            #expect(matches, "glyphs differ from isolated painting for \(samples[row])")
        }
    }

    /// Cycle through a working set larger than one atlas page. Compare
    /// each repaired frame with the same text in isolated textures.
    package static func compareResidency<R: GPUViewTestRenderer>(make: () throws -> R) throws {
        let variants = 8
        func render(
            isolated: Bool, steps: Range<Int>, check: (Int, GPUViewTestPixels) throws -> Void
        ) throws {
            let renderer = try make()
            defer { renderer.shutDown() }
            renderer.attachOutput()
            return try withUI(renderer) { context in
                let root = View()
                root.frame = Rect(width: 512, height: 512)
                root.backgroundColor = Color(0.15, 0.14, 0.21, 1)
                let labels = (0..<20).map { i in
                    let label = Label()
                    label.frame = Rect(
                        x: Double(i % 2 * 256), y: Double(i / 2 * 50), width: 256, height: 50)
                    label.fontSize = i.isMultiple(of: 2) ? 24 : 26
                    if isolated { label.cornerRadius = 0.5 }
                    root.addSubview(label)
                    return label
                }
                let publisher = ViewLayerPublisher(context: context)
                for step in steps {
                    let variant = step % variants
                    for (i, label) in labels.enumerated() {
                        let tint = Float(variant * labels.count + i) / 256
                        label.textColor = Color(0.3 + tint, 0.7, 0.8, 1)
                        label.text = variant.isMultiple(of: 2) ? "0123456789" : "9876543210"
                    }
                    _ = try publisher.publish(roots: [root])
                    try check(step, renderer.capture())
                }
                try publisher.invalidate()
            }
        }
        // Check both retained routes against a cold renderer. A reused
        // isolated painting can itself have stale foreground coverage.
        var expected: [[UInt8]] = []
        for step in 0..<variants {
            try render(isolated: true, steps: step..<(step + 1)) { _, pixels in
                try #require(pixels.glyphs == 0)
                expected.append(pixels.bytes)
            }
        }
        for isolated in [true, false] {
            try render(isolated: isolated, steps: 0..<(variants * 2)) { step, pixels in
                let equal = pixels.bytes.elementsEqual(expected[step % variants])
                try #require(equal, "foreground at step \(step), isolated \(isolated)")
                if isolated {
                    try #require(pixels.glyphs == 0)
                } else {
                    try #require(pixels.glyphs > 0 && pixels.repainted == 0)
                    if step >= variants {
                        try #require(pixels.glyphMisses == 0, "evicted ink at step \(step)")
                    }
                }
            }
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
            var extra = 0
            for step in (LabelTable.warm + 1)...LabelTable.last {
                scene.table.advance(to: step)
                scene.placeMark(step)
                _ = try publisher.publish(roots: [scene.root])
                let pixels = try live.capture()
                try #require(pixels.reusedPlan == true, "no retained plan at step \(step)")
                let metrics = publisher.lastMetrics
                try #require(metrics.snapshotsAuthored == 0, "full snapshot at step \(step)")
                try #require(metrics.paintReplacements == metrics.contentCacheHits)
                try #require(
                    pixels.rebound == Int(metrics.paintReplacements),
                    "paint re-lowered at step \(step)")
                // The background, moving marker and any false positives
                // together should cost at most one more leaf of tests.
                let overhead = pixels.candidates - pixels.rebound
                try #require(
                    (0...16).contains(overhead),
                    "repair examined \(pixels.candidates) commands at step \(step)")
                extra = max(extra, overhead)
                try #require(pixels.glyphs > 0, "no direct glyphs at step \(step)")
                try #require(pixels.glyphMisses == 0, "cold glyphs at step \(step)")
                try #require(pixels.repainted == 0, "repainted labels at step \(step)")
                hits += publisher.lastMetrics.contentCacheHits
                registered += publisher.lastMetrics.contentRegistrations
                let advanced = !previous.bytes.elementsEqual(pixels.bytes)
                try #require(advanced, "unchanged table at step \(step)")
                previous = pixels
                reference.attachOutput()
                let expected = try withUI(reference) { fresh in
                    let oracle = ViewLayerPublisher(context: fresh)
                    let root = Scene(step)
                    // The half-point corner is entirely outside the
                    // number's ink. A mask requires one composited label.
                    for cell in root.table.subviews { cell.cornerRadius = 0.5 }
                    _ = try oracle.publish(roots: [root.root])
                    let result = try reference.capture()
                    try oracle.invalidate()
                    return result
                }
                detach(reference)
                try #require(expected.glyphs == 0)
                try #require(
                    expected.reusedPlan == false, "reference retained a plan at step \(step)")
                let equal = pixels.bytes.elementsEqual(expected.bytes)
                if !equal {
                    let first = pixels.bytes.indices.first {
                        pixels.bytes[$0] != expected.bytes[$0]
                    }!
                    let x = first / 4 % pixels.width
                    let y = first / 4 / pixels.width
                    print("First difference (\(x),\(y))", pixels.pixel(x, y), expected.pixel(x, y))
                }
                try #require(equal, "table differs from a fresh scene at step \(step)")
            }
            let creations = text.layoutCreationCount - before
            print(
                "Table layouts=\(creations) registered=\(registered) shared=\(hits) maxExtraCandidates=\(extra)"
            )
            #expect(creations == 0)
            #expect(registered == 0)
            #expect(hits == 52_560)
            try publisher.invalidate()
        }
    }
}
