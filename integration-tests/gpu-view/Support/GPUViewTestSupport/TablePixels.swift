import AppHostBundle
import Layers
import MutationScenes
import BitmeadowUI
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
        let bundle = BitmeadowAppHostBundle(resourceHost: resources)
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
        try compareText(scale: scale, repeated: false, make: make)
        try compareText(scale: scale, repeated: true, make: make)
        try compareText(scale: scale, repeated: false, resized: true, make: make)
        try compareCutLines(make: make)
        try comparePlacedLines(scale: scale, make: make)
        try compareSpannedText(scale: scale, make: make)
    }

    /// A cell places text that it truncates or wraps where a texture of
    /// the cell's own size shows it: the cell is wider than the narrowest
    /// container that gives those lines, by whole points and a fraction.
    private static func compareSpannedText<R: GPUViewTestRenderer>(
        scale: Double, make: () throws -> R
    ) throws {
        let samples = [
            "office desk and chair by the window", "سلام عليكم ورحمة الله وبركاته",
            "A👩‍🔬B and more text after it", "שלום עולם טוב מאוד היום",
        ]
        let modes: [(LineBreakMode, Int)] = [
            (.byTruncatingTail, 1), (.byTruncatingMiddle, 1), (.byWordWrapping, 2),
            (.byTruncatingHead, 1), (.byTruncatingTail, 2), (.byWordWrapping, 3),
        ]
        let alignments: [Label.Alignment] = [.leading, .center, .trailing]
        func cell(_ id: Int) -> Rect {
            Rect(
                x: Double(id % 3) * 170 + 3.5, y: Double(id / 3 * 64),
                width: 88.25 + Double(id) * 2.75, height: 62)
        }
        func rendered(isolated: Bool) throws -> GPUViewTestPixels {
            let renderer = try make()
            defer { renderer.shutDown() }
            renderer.attachOutput()
            return try withUI(renderer) { context in
                let root = View()
                root.frame = Rect(width: 512, height: 512)
                root.backgroundColor = Color(0.24, 0.18, 0.51, 1)
                for row in 0..<8 {
                    for col in 0..<3 {
                        let id = row * 3 + col
                        let label = Label(samples[id % samples.count])
                        (label.lineBreakMode, label.numberOfLines) = modes[id % modes.count]
                        label.alignment = alignments[(row + col) % alignments.count]
                        label.fontSize = row.isMultiple(of: 2) ? 13 : 17
                        label.frame = cell(id)
                        if isolated { label.cornerRadius = 0.5 }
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
        // The plain cells can carry ellipses and several lines in one
        // sequence. Rounded clipping forces the independent image path.
        if scale == 1 { try #require(actual.glyphs > 0) }
        try #require(expected.glyphs == 0)
        try #require(actual.bytes.count == expected.bytes.count && actual.width == expected.width)
        var differing = 0
        var deepest = 0
        // Both Macs differed only in RGB on one 17-point Arabic sample per scale.
        // Keep alpha, all other cells and the Vulkan comparison exact.
        var allowance = 0
        var sample = Rect()
        #if os(macOS)
        if scale == 3.5 { (allowance, sample) = (1, cell(17)) }
        if scale == 4 { (allowance, sample) = (6, cell(5)) }
        #endif
        var (left, top, right, bottom) = (Int.max, Int.max, -1, -1)
        for index in actual.bytes.indices where actual.bytes[index] != expected.bytes[index] {
            differing += 1
            deepest = max(deepest, abs(Int(actual.bytes[index]) - Int(expected.bytes[index])))
            let (x, y) = (index / 4 % actual.width, index / 4 / actual.width)
            let point = Point(x: (Double(x) + 0.5) / scale, y: (Double(y) + 0.5) / scale)
            if index % 4 == 3 || !sample.contains(point) { allowance = 0 }
            (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x), max(bottom, y))
        }
        #expect(
            deepest <= 1 && differing <= allowance,
            "a cell places spanned text unlike isolated text: \(differing) bytes by up to \(deepest), in pixels (\(left), \(top)) to (\(right), \(bottom)) of \(actual.width) across"
        )
    }

    /// A cell places the ink of a line by its alignment and direction where
    /// a texture of the cell's own size shows that line, whether the cell
    /// is narrower than the line or wider, at whole and fractional widths.
    private static func comparePlacedLines<R: GPUViewTestRenderer>(
        scale: Double, make: () throws -> R
    ) throws {
        let samples = ["office desk", "سَلَام abc", "A👩‍🔬B and more", "שָׁלוֹם"]
        let alignments: [Label.Alignment] = [.leading, .center, .trailing]
        func rendered(isolated: Bool) throws -> GPUViewTestPixels {
            let renderer = try make()
            defer { renderer.shutDown() }
            renderer.attachOutput()
            return try withUI(renderer) { context in
                let root = View()
                root.frame = Rect(width: 512, height: 512)
                root.backgroundColor = Color(0.24, 0.18, 0.51, 1)
                for row in 0..<12 {
                    for wide in [false, true] {
                        let label = Label(samples[row % samples.count])
                        label.alignment = alignments[row / samples.count]
                        label.fontSize = row.isMultiple(of: 2) ? 17 : 27
                        label.frame = Rect(
                            x: wide ? 200 : 8 + Double(row * 3), y: Double(row * 42),
                            width: wide ? 230.25 + Double(row) : 30 + Double(row) * 7.5,
                            height: 42)
                        if isolated { label.cornerRadius = 0.5 }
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
        // At 4× a cell this tall takes a texture of its own, placed the same.
        try #require((actual.glyphs > 0 || scale >= 4) && expected.glyphs == 0)
        #expect(actual.bytes == expected.bytes, "a cell places its line unlike isolated text")
    }

    /// A cell narrower than its line cuts the ink where an ancestor of
    /// that width cuts a label wide enough for the whole line.
    private static func compareCutLines<R: GPUViewTestRenderer>(make: () throws -> R) throws {
        let samples = ["office desk", "e\u{301} fj and more", "0123456789", "A👩‍🔬B and more"]
        func rendered(cut: Bool) throws -> GPUViewTestPixels {
            let renderer = try make()
            defer { renderer.shutDown() }
            renderer.attachOutput()
            return try withUI(renderer) { context in
                let root = View()
                root.frame = Rect(width: 512, height: 512)
                root.backgroundColor = Color(0.24, 0.18, 0.51, 1)
                for (row, text) in samples.enumerated() {
                    let label = Label(text)
                    label.fontSize = row.isMultiple(of: 2) ? 17 : 27
                    let cell = Rect(
                        x: Double(row * 20), y: Double(row * 42), width: 30 + Double(row) * 7.5,
                        height: 42)
                    if cut {
                        label.frame = cell
                        root.addSubview(label)
                    } else {
                        let ancestor = View()
                        ancestor.clipsToBounds = true
                        ancestor.frame = cell
                        label.frame = Rect(width: 400, height: 42)
                        ancestor.addSubview(label)
                        root.addSubview(ancestor)
                    }
                }
                let publisher = ViewLayerPublisher(context: context)
                _ = try publisher.publish(roots: [root])
                let pixels = try renderer.capture()
                try publisher.invalidate()
                return pixels
            }
        }
        let actual = try rendered(cut: true)
        let expected = try rendered(cut: false)
        #expect(actual.bytes == expected.bytes, "a cell cuts its line unlike an ancestor")
    }

    private static func compareText<R: GPUViewTestRenderer>(
        scale: Double, repeated: Bool, resized: Bool = false, make: () throws -> R
    ) throws {
        let samples =
            resized
            ? [
                "office", "center", "trailing", "e\u{301}", "سَلَام abc",
                "text that is long enough to truncate at both sizes", "重叠", "🙂", "A👩‍🔬B", "fj",
                "wrapping across several words and lines", "  abc ",
            ]
            : repeated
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
                        if resized {
                            switch row {
                            case 1: label.alignment = .center
                            case 2: label.alignment = .trailing
                            case 5: label.lineBreakMode = .byTruncatingTail
                            case 10:
                                label.numberOfLines = 2
                                label.lineBreakMode = .byWordWrapping
                            default: break
                            }
                        }
                        if resized && !isolated {
                            // Compare a resized label with isolated text laid
                            // out directly at the final width.
                            let target = label.frame
                            label.frame = Rect(width: col == 0 ? 154.25 : 299.25, height: 42)
                            label.displayIfNeeded()
                            label.frame = target
                        }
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

    private static func sizes() -> [Rect] {
        let probe = Label("100.0")
        probe.fontSize = 13
        let fit = (probe.intrinsicContentSize.width + 12) * 32
        let widths = [800, 960.5, 1210, fit - 1, fit, fit + 1, 1900, 2160, 2560]
        let trace =
            widths + [2340, 2090] + widths.dropLast().reversed() + [
                1210, 1900, 2160, 1900, 1900, 1900, 800,
            ]
        return trace.enumerated().map { step, width in
            let height =
                step == trace.count - 3 || step == trace.count - 2
                ? 1100 : 600 + (width - 800) * 840 / 1760
            return Rect(width: width, height: height)
        }
    }

    /// Time only mutation through acceptance, with no readback or submission.
    package static func resizePublication(_ renderer: any GPUViewTestRenderer) throws {
        defer { renderer.shutDown() }
        try withUI(renderer) { context in
            let table = LabelTable(at: 0)
            let publisher = ViewLayerPublisher(context: context)
            let text = table.uiContext.services.textSystem
            for (step, frame) in sizes().enumerated() {
                let before = text.layoutCreationCount
                let start = ContinuousClock.now
                table.frame = frame
                _ = try publisher.publish(roots: [table])
                let elapsed = start.duration(to: .now) / .nanoseconds(1)
                let created = text.layoutCreationCount - before
                // A cell only places and cuts its line, narrower or wider.
                if step > 0 {
                    try #require(created == 0, "new paragraphs at step \(step)")
                    try #require(publisher.lastMetrics.registrationsCreated == 0)
                    try #require(publisher.lastMetrics.paintBytes == 0)
                    try #require(publisher.lastMetrics.snapshotsAuthored <= 1)
                    try #require(publisher.lastMetrics.paintReplacements == 0)
                }
                print(
                    "publication \(step) \(frame.size.width) \(renderer.store.revision) \(created) \(Int(elapsed))"
                )
            }
            table.frame = Rect(width: 2160, height: 1200)
            _ = try publisher.publish(roots: [table])
            let cells = table.subviews
            let store = renderer.store
            let first = try #require(store.publish())
            let id = try #require(publisher.visualLayer(for: cells[0])).id.rawValue
            let original = try #require(first.tree.get(id)?.model.properties)
            let baseline = store.snapshotUsage.bytes
            var last = first
            for step in 0..<16 {
                let resize = step % 4 >= 2
                let delta = step.isMultiple(of: 2) ? 1.0 : -1.0
                let start = ContinuousClock.now
                for cell in cells {
                    var frame = cell.frame
                    frame.x += delta
                    if resize { frame.width += delta }
                    cell.frame = frame
                }
                _ = try publisher.publish(roots: [table])
                let accepted = ContinuousClock.now
                let prior = last.revision
                last = try #require(store.publish())
                let published = ContinuousClock.now
                let peak = store.snapshotUsage.bytes
                while store.reclaimSnapshots() != 0 {}
                let end = ContinuousClock.now
                let metrics = publisher.lastMetrics
                try #require(metrics.snapshotsAuthored == 0)
                try #require(metrics.placementsAuthored == cells.count)
                try #require(first.tree.get(id)?.model.properties == original)
                let stable = last.tree.layers.detachedStorage(from: first.tree.layers)
                try #require(stable?.records == 0, "placement copied stable layer records")
                try #require(
                    last.tree.get(id)?.model.properties.bounds.w == Float(cells[0].frame.width))
                try #require(
                    last.tree.get(id)?.model.properties.position.x == Float(cells[0].frame.x))
                try #require(last.baseRevision == prior && last.changed.count == cells.count)
                try #require(metrics.paintReplacements == 0 && metrics.registrationsCreated == 0)
                func ns(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> Int {
                    Int(a.duration(to: b) / .nanoseconds(1))
                }
                print(
                    "held \(step) \(resize) \(metrics.snapshotsAuthored) \(metrics.stagedBytes) \(ns(start,accepted)) \(ns(accepted,published)) \(ns(published,end)) \(baseline) \(peak) \(store.snapshotUsage.bytes)"
                )
            }
            withExtendedLifetime((first, last)) {}
            try publisher.invalidate()
        }
    }

    /// Lines of either direction under each alignment, in cells that a
    /// resize makes narrower and wider than their text.
    private final class AlignedTable: View {
        private let cells: [Label]

        override init() {
            let texts = ["12.5", "office", "שלום", "سلام 7", "abc שלום", "A👩‍🔬B"]
            let alignments: [Label.Alignment] = [.leading, .center, .trailing]
            cells = (0..<192).map { id in
                let label = Label(texts[id % texts.count])
                label.alignment = alignments[id / texts.count % alignments.count]
                label.fontSize = id.isMultiple(of: 4) ? 17 : 13
                label.textColor = Color(0.42, 0.43, 0.46, 1)
                return label
            }
            super.init()
            for label in cells {
                addSubview(label)
                setIntrinsicSizeDependency(on: label, enabled: false)
            }
        }

        override func layout() {
            super.layout()
            let size = bounds.size
            for (id, label) in cells.enumerated() {
                label.frame = Rect(
                    x: Double(id % 32) * size.width / 32 + 8,
                    y: Double(id / 32) * size.height / 6 + 2,
                    width: size.width / 32 - 12, height: 24)
            }
        }
    }

    /// Text that its cell truncates or wraps, in either direction under
    /// each alignment. The replay gives every cell a width of its own.
    private final class SpannedTable: View {
        static let size = Size(width: 1728, height: 576)
        let cells: [Label]
        var widths: [Double] {
            didSet { setNeedsLayout() }
        }

        init(widths: [Double]) {
            let texts = [
                "office desk and chair by the window", "سلام عليكم ورحمة الله وبركاته",
                "A👩‍🔬B and more text after it", "שלום עולם טוב מאוד היום",
                "12345.678901 and 0.25 of it", "e\u{301}tude fj wraps across words",
            ]
            let modes: [(LineBreakMode, Int)] = [
                (.byTruncatingTail, 1), (.byTruncatingHead, 1), (.byTruncatingMiddle, 1),
                (.byWordWrapping, 2), (.byTruncatingTail, 2), (.byWordWrapping, 3),
            ]
            let alignments: [Label.Alignment] = [.leading, .center, .trailing]
            cells = (0..<108).map { id in
                let label = Label(texts[id % texts.count])
                (label.lineBreakMode, label.numberOfLines) = modes[id / texts.count % modes.count]
                label.alignment = alignments[id / 36]
                label.fontSize = id.isMultiple(of: 4) ? 17 : 13
                label.textColor = Color(0.42, 0.43, 0.46, 1)
                return label
            }
            self.widths = widths
            super.init()
            frame = Rect(origin: .zero, size: Self.size)
            for label in cells {
                addSubview(label)
                setIntrinsicSizeDependency(on: label, enabled: false)
            }
        }

        override func layout() {
            super.layout()
            for (id, label) in cells.enumerated() {
                label.frame = Rect(
                    x: Double(id % 12) * 144 + 4.25, y: Double(id / 12) * 64 + 2,
                    width: widths[id], height: 60)
            }
        }

        /// The widths that break or cut a cell's text as `width` does,
        /// as its label holds them: a single line gives way to its natural
        /// layout at the first width that holds all of it.
        func span(of id: Int, at width: Double) -> Range<Double> {
            let label = cells[id]
            let natural = label.intrinsicContentSize.width
            if label.numberOfLines == 1, natural <= width + 1 { return width..<width.nextUp }
            let system = uiContext.services.textSystem
            let layout = TextLayout(
                runs: [TextRun(text: label.text, font: label.font)], spanning: width,
                alignment: .leading, lineBreakMode: label.lineBreakMode,
                numberOfLines: label.numberOfLines, textSystem: system)
            guard layout.widths != nil else { return width..<width.nextUp }
            // Ask the layout about the whole widths on either side, as far
            // as a step moves a cell.
            let whole = width.rounded(.down)
            var from = whole
            while from > 1, whole - from < 10, layout.holds(containerWidth: from - 1, in: system) {
                from -= 1
            }
            var below = whole + 1
            while below - whole <= 10, layout.holds(containerWidth: below, in: system) {
                below += 1
            }
            guard label.numberOfLines == 1 else { return from..<below }
            let end = min(below, (natural - 1).rounded(.down))
            return from..<max(from.nextUp, end)
        }
    }

    /// Give every truncated or wrapped cell a width, then the two ends of
    /// the widths that break its text alike. Each is the scene a fresh
    /// table of those widths shows, and the two ends ask for no paragraph,
    /// no drawing and no paint.
    private static func resizeSpanned<R: GPUViewTestRenderer>(
        _ live: R, _ reference: R,
        attach: (R, Double, Double) throws -> Void, detach: (R) -> Void
    ) throws {
        let size = SpannedTable.size
        try attach(live, size.width, size.height)
        defer { detach(live) }
        try withUI(live) { context in
            let count = 108
            let table = SpannedTable(widths: Array(repeating: 30, count: count))
            let text = table.uiContext.services.textSystem
            let publisher = ViewLayerPublisher(context: context)
            var held = 0
            for (step, base) in [44.5, 71, 103.25, 126, 58, 71].enumerated() {
                let spans = (0..<count).map { table.span(of: $0, at: base) }
                let ends = [
                    Array(repeating: base, count: count),
                    spans.map { max($0.lowerBound, base - 9.5) },
                    spans.map { span in
                        let top = span.upperBound.isFinite ? span.upperBound - 0.25 : base + 9.75
                        return max(span.lowerBound, min(top, base + 9.75))
                    },
                ]
                for (end, widths) in ends.enumerated() {
                    table.widths = widths
                    let before = text.layoutCreationCount
                    if end > 0 {
                        table.layoutIfNeeded()
                        let dirty = table.subviews.filter { $0.needsDisplay }.count
                        try #require(dirty == 0, "\(dirty) recordings at step \(step) end \(end)")
                        held += zip(widths, ends[0]).filter { abs($0 - $1) >= 1 }.count
                    }
                    _ = try publisher.publish(roots: [table])
                    if end > 0 {
                        let created = text.layoutCreationCount - before
                        try #require(created == 0, "\(created) paragraphs at step \(step)")
                        try #require(publisher.lastMetrics.registrationsCreated == 0)
                        try #require(publisher.lastMetrics.paintBytes == 0)
                        try #require(publisher.lastMetrics.paintReplacements == 0)
                    }
                    let shown = try live.capture()
                    if step == 0, end > 0 {
                        // The image of the ink is the one already painted.
                        // Later steps replace text, and the frames after
                        // move what that leaves on a sparse page.
                        try #require(shown.repainted == 0, "repainted at end \(end)")
                    }
                    let actual = shown.bytes
                    try attach(reference, size.width, size.height)
                    let expected = try withUI(reference) { fresh in
                        let other = SpannedTable(widths: widths)
                        let oracle = ViewLayerPublisher(context: fresh)
                        _ = try oracle.publish(roots: [other])
                        let pixels = try reference.capture()
                        try oracle.invalidate()
                        return pixels.bytes
                    }
                    detach(reference)
                    let matches = actual.elementsEqual(expected)
                    try #require(matches, "spanned text at step \(step) end \(end) of \(base)")
                }
            }
            // The ends lie whole points from where the text was laid out.
            try #require(held > count, "only \(held) cells moved within their widths")
            try publisher.invalidate()
        }
    }

    package static func resize<R: GPUViewTestRenderer>(
        following: Bool, make: () throws -> R,
        attach: (R, Double, Double) throws -> Void, detach: (R) -> Void
    ) throws {
        let live = try make()
        defer { live.shutDown() }
        let reference = try make()
        defer { reference.shutDown() }
        if !following {
            try compareClippedLabels(live, reference, attach: attach, detach: detach)
            try resizeSpanned(live, reference, attach: attach, detach: detach)
        }
        try resize(
            following: following, live, reference, attach: attach, detach: detach,
            table: { LabelTable(at: 0) })
        // An aligned line moves within its cell and keeps its drawing too.
        try resize(
            following: following, live, reference, attach: attach, detach: detach,
            table: { AlignedTable() })
    }

    private static func resize<R: GPUViewTestRenderer>(
        following: Bool, _ live: R, _ reference: R,
        attach: (R, Double, Double) throws -> Void, detach: (R) -> Void,
        table make: @MainActor () -> View
    ) throws {
        try withUI(live) { context in
            let table = make()
            let text = table.uiContext.services.textSystem
            let publisher = ViewLayerPublisher(context: context)
            var previous = [UInt8]()
            var last = Rect.zero
            for (step, frame) in sizes().enumerated() {
                let w = following ? frame.size.width : 2560
                let h = following ? frame.size.height : 1440
                if step == 0 || (following && frame != last) { try attach(live, w, h) }
                table.frame = frame
                let before = text.layoutCreationCount
                if step > 0 {
                    table.layoutIfNeeded()
                    let dirty = table.subviews.filter { $0.needsDisplay }.count
                    try #require(dirty == 0, "\(dirty) recordings requested at step \(step)")
                }
                _ = try publisher.publish(roots: [table])
                if step > 0 {
                    try #require(text.layoutCreationCount == before, "paragraphs at step \(step)")
                    try #require(publisher.lastMetrics.registrationsCreated == 0)
                    try #require(publisher.lastMetrics.paintBytes == 0)
                    try #require(publisher.lastMetrics.paintReplacements == 0)
                }
                if frame == last {
                    try #require(publisher.lastMetrics.commits == 0)
                } else {
                    previous = try live.capture().bytes
                }
                try attach(reference, w, h)
                let expected = try withUI(reference) { fresh in
                    let other = make()
                    other.frame = frame
                    let oracle = ViewLayerPublisher(context: fresh)
                    _ = try oracle.publish(roots: [other])
                    let pixels = try reference.capture()
                    try oracle.invalidate()
                    return pixels.bytes
                }
                detach(reference)
                let matches = previous.elementsEqual(expected)
                try #require(
                    matches,
                    "size \(frame) step \(step) revision \(live.store.revision) following \(following)"
                )
                last = frame
            }
            try publisher.invalidate()
        }
    }

    /// Render the warmed table at five fitting sizes in a fixed cycle, with
    /// no readback or comparison. Every visit to a size repeats the same
    /// work, so a profile of `measured` attributes one identical trace.
    /// `render` submits the frame and returns the glyphs it missed and the
    /// paintings it repainted. A fitting size moves the labels and keeps
    /// their text, so a warmed step creates no paragraph, misses no glyph
    /// and repaints nothing.
    package static func resizeRender<R: GPUViewTestRenderer>(
        following: Bool, make: () throws -> R,
        attach: (R, Double, Double) throws -> Void,
        render: (R) throws -> (glyphMisses: UInt64, repainted: UInt64)
    ) throws {
        let live = try make()
        defer { live.shutDown() }
        let widths = [1900.0, 2160, 2560, 2340, 2090]
        try withUI(live) { context in
            let table = LabelTable(at: 0)
            let publisher = ViewLayerPublisher(context: context)
            let text = table.uiContext.services.textSystem
            if !following { try attach(live, 2560, 1440) }
            @MainActor func replay(_ steps: Range<Int>) throws -> (UInt64, UInt64) {
                var glyphMisses: UInt64 = 0
                var repainted: UInt64 = 0
                for step in steps {
                    let width = widths[step % widths.count]
                    let height = 600 + (width - 800) * 840 / 1760
                    if following { try attach(live, width, height) }
                    table.frame = Rect(width: width, height: height)
                    _ = try publisher.publish(roots: [table])
                    let work = try render(live)
                    glyphMisses += work.glyphMisses
                    repainted += work.repainted
                }
                return (glyphMisses, repainted)
            }
            _ = try replay(0..<(widths.count * 2))
            let before = text.layoutCreationCount
            let (glyphMisses, repainted) = try measured {
                try replay((widths.count * 2)..<(widths.count * 18))
            }
            #expect(text.layoutCreationCount == before, "new paragraphs between fitting sizes")
            #expect(glyphMisses == 0, "glyphs missed between fitting sizes")
            #expect(repainted == 0, "paintings repainted between fitting sizes")
            try publisher.invalidate()
        }
    }

    /// Profilers select the replay's warmed steps by this frame.
    @inline(never) private static func measured<T>(_ body: () throws -> T) rethrows -> T {
        try body()
    }

    /// Start with identical short cells. Expose the descenders, move the
    /// ancestor clip, edit one cell, then grow it and cross the fit boundary.
    private static func compareClippedLabels<R: GPUViewTestRenderer>(
        _ live: R, _ reference: R,
        attach: (R, Double, Double) throws -> Void, detach: (R) -> Void
    ) throws {
        func place(_ root: View, _ step: Int, isolated: Bool) {
            root.clipsToBounds = true
            root.frame = Rect(x: 2.25, y: 3.5, width: step == 2 ? 32 : 190, height: 100)
            if root.subviews.isEmpty {
                for _ in 0..<2 {
                    let label = Label("999.9")
                    if isolated { label.cornerRadius = 0.5 }
                    root.addSubview(label)
                }
            }
            for (i, view) in root.subviews.enumerated() {
                guard let label = view as? Label else { continue }
                let tall = i == 1 && step > 0
                let width = tall ? [90.0, 140, 140, 140, 158, 21, 148][step] : 90
                label.frame = Rect(
                    x: tall ? 8.25 : 1.5, y: Double(i * 40), width: width,
                    height: tall ? 32 : 9)
                if tall && step >= 3 { label.textColor = Color(1, 0.2, 0.1, 1) }
            }
        }
        try attach(live, 200, 110)
        defer { detach(live) }
        try withUI(live) { context in
            let root = View()
            let publisher = ViewLayerPublisher(context: context)
            for step in 0...6 {
                place(root, step, isolated: false)
                _ = try publisher.publish(roots: [root])
                if step == 1 || step == 4 {
                    try #require(publisher.lastMetrics.registrationsCreated == 0)
                }
                let actual = try live.capture()
                try attach(reference, 200, 110)
                let expected = try withUI(reference) { fresh in
                    let other = View()
                    place(other, step, isolated: true)
                    let oracle = ViewLayerPublisher(context: fresh)
                    _ = try oracle.publish(roots: [other])
                    let image = try reference.capture()
                    try oracle.invalidate()
                    return image
                }
                detach(reference)
                let same = actual.bytes.elementsEqual(expected.bytes)
                try #require(same, "clipped label mismatch at step \(step)")
            }
            try publisher.invalidate()
            try #require(publisher.retainedPaintRegistrationCount == 0)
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
