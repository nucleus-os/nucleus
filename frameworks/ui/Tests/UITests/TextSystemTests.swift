import TextBackend
import UITestSupport
import Testing

@testable import BitmeadowUI

@MainActor
@Suite(.uiContext) struct TextSystemTests {
    final class RecordingBackend: TextLayoutBackend {
        var generation: UInt64 = 1
        var creationCount = 0
        var reusedShapes = 0
        var inkExtent = Size.zero
        var rightToLeft = false
        /// The container widths that break the text alike, span by span.
        var spans: [Range<Double>] = []
        /// The span each layout was made for, by handle.
        var made: [UInt64: Range<Double>] = [:]
        /// How often a layout was asked about another width.
        var askCount = 0
        var alignments: [TextAlignment] = []
        var releaseCount = 0
        var glyphQueryCount = 0
        var selectionQueryCount = 0

        nonisolated var measurer: TextMeasurer {
            TextMeasurer { attributedText, _, _ in
                TextMeasurement(
                    usedRect: Rect(x: 0, y: 0, width: 40, height: 10),
                    lines: [
                        TextLayoutLine(
                            text: attributedText.string,
                            frame: Rect(x: 0, y: 0, width: 40, height: 10),
                            baselineOffsetFromTop: 8)
                    ],
                    didExceedMaximumLineCount: false)
            }
        }

        func resolveFont(
            _ descriptor: FontDescriptor
        ) -> ResolvedFontDescriptor? {
            ResolvedFontDescriptor(
                familyName: descriptor.familyName ?? "Test",
                postScriptName: "Test",
                pointSize: descriptor.pointSize,
                weight: descriptor.weight,
                width: descriptor.width,
                slant: descriptor.slant
            )
        }

        func fontMetrics(for descriptor: FontDescriptor) -> FontMetrics? {
            FontMetrics(
                ascender: 8,
                descender: 2,
                leading: 1,
                capHeight: 7,
                xHeight: 5
            )
        }

        func createLayout(
            _ attributedText: AttributedText,
            containerWidth: Double?,
            paragraphStyle: ParagraphStyle,
            scale: Float
        ) -> TextBackendLayout? {
            creationCount += 1
            alignments.append(paragraphStyle.alignment)
            var result = TextBackendLayout(
                handle: TextLayoutHandle(rawValue: UInt64(creationCount)),
                usedRect: Rect(x: 0, y: 0, width: 40, height: 10),
                lines: [
                    TextLayoutLine(
                        text: attributedText.string,
                        frame: Rect(x: 0, y: 0, width: 40, height: 10),
                        baselineOffsetFromTop: 8
                    )
                ]
            )
            result.inkExtent = inkExtent
            result.isRightToLeft = rightToLeft
            return result
        }

        /// Makes the layout for the narrowest width of the span that holds
        /// `containerWidth`, and knows only the asked whole width of it, as
        /// a backend that spans widths does.
        func createLayout(
            _ attributedText: AttributedText,
            spanning containerWidth: Double,
            paragraphStyle: ParagraphStyle,
            reusing shape: TextLayoutStorage?
        ) -> TextBackendLayout? {
            if shape != nil { reusedShapes += 1 }
            var result = createLayout(
                attributedText, containerWidth: containerWidth, paragraphStyle: paragraphStyle,
                scale: 1)
            if let widths = spans.first(where: { $0.contains(containerWidth) }) {
                let whole = containerWidth.rounded(.down)
                result?.widths = whole..<(whole + 1)
                result?.asksWidths = true
                result?.usedRect.size.width = widths.lowerBound
                made[UInt64(creationCount)] = widths
            }
            return result
        }

        func layout(_ handle: TextLayoutHandle, holdsContainerWidth width: Double) -> Bool {
            askCount += 1
            return made[handle.rawValue]?.contains(width) == true
        }

        func releaseLayout(_ handle: TextLayoutHandle) {
            releaseCount += 1
        }

        func glyphPosition(
            at point: Point,
            in handle: TextLayoutHandle
        ) -> TextGlyphPosition? {
            glyphQueryCount += 1
            return TextGlyphPosition(utf16Offset: 1)
        }

        func caretGeometry(
            atUTF16Offset offset: Int,
            affinity: TextAffinity,
            in handle: TextLayoutHandle
        ) -> TextCaretGeometry? {
            TextCaretGeometry(
                rect: Rect(x: Double(offset) * 4, y: 0, width: 1, height: 10),
                affinity: affinity
            )
        }

        func selectionRects(
            forUTF16Range range: Range<Int>,
            in handle: TextLayoutHandle
        ) -> [TextSelectionRect]? {
            selectionQueryCount += 1
            return [
                TextSelectionRect(
                    rect: Rect(
                        x: Double(range.lowerBound) * 4,
                        y: 0,
                        width: Double(range.count) * 4,
                        height: 10
                    ))
            ]
        }
    }

    @Test func shapeReuseRequiresTheSameBackendAndFonts() {
        let system = TextSystem()
        let first = RecordingBackend()
        system.installBackend(first)
        let layout = TextLayout(text: "two words", font: Font(pointSize: 13), textSystem: system)
        _ = layout.spanning(64, in: system)
        #expect(first.reusedShapes == 1)
        first.generation += 1
        _ = layout.spanning(48, in: system)
        #expect(first.reusedShapes == 1)
        let second = RecordingBackend()
        system.installBackend(second)
        _ = layout.spanning(42, in: system)
        #expect(second.reusedShapes == 0)
        #expect(second.creationCount == 1)
    }

    @Test func shortLabelsShareLayoutAndOnlyMatchingInk() throws {
        let first = Label("Résumé")
        let other = Label(first.text)
        let system = first.uiContext.services.textSystem
        let backend = RecordingBackend()
        system.installBackend(backend)
        func draw(_ label: Label, width: Double = 100) -> PaintRecording {
            label.frame = Rect(width: width, height: 20)
            let canvas = GraphicsContext(textSystem: system)
            label.draw(in: canvas)
            return canvas.recording
        }
        let original = draw(first)
        let same = draw(other)
        #expect(original == same)
        #expect(backend.creationCount == 1)
        other.textColor = Color(1, 0, 0, 1)
        #expect(original != draw(other))
        #expect(backend.creationCount == 1)
        other.text = "Re\u{301}sume\u{301}"
        #expect(other.text == first.text)
        _ = draw(other)
        #expect(backend.creationCount == 2)
        // Neither a width nor an alignment changes a single clipped line.
        other.text = first.text
        _ = draw(other, width: 50)
        other.fontSize = 17
        let leading = draw(other)
        other.alignment = .center
        #expect(draw(other) != leading)
        #expect(backend.creationCount == 3)
        backend.generation += 1
        let refreshed = draw(first)
        #expect(backend.creationCount == 4)
        #expect(refreshed != original)
        let replacement = RecordingBackend()
        system.installBackend(replacement)
        #expect(draw(first) != refreshed)
        #expect(replacement.creationCount == 1)
        #expect(backend.releaseCount < backend.creationCount)
    }

    /// The text backend aligns a line it lays out for a width, which the
    /// allowance of a second line forces. A label places its natural line
    /// at the same origin, in either direction and at a fractional width.
    @Test func aLabelPlacesItsNaturalLineWhereTheBackendAlignsIt() throws {
        // The suite's other tests leave their own backend in its text system.
        let system = testTextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))
        let alignments: [(Label.Alignment, TextAlignment)] = [
            (.leading, .leading), (.center, .center), (.trailing, .trailing),
        ]
        for text in ["office", "  abc ", "e\u{301} fj", "سَلَام abc", "שָׁלוֹם", "A👩‍🔬B"] {
            for (alignment, expected) in alignments {
                for width in [163.5, 240, 300.75] {
                    let label = Label(text)
                    label.fontSize = 17
                    label.alignment = alignment
                    label.frame = Rect(width: width, height: 30)
                    let runs = [TextRun(text: text, font: label.font)]
                    let natural = TextLayout(runs: runs, textSystem: system)
                    let aligned = TextLayout(
                        runs: runs, containerWidth: width, alignment: expected,
                        lineBreakMode: .byWordWrapping, numberOfLines: 2, textSystem: system)
                    try #require(natural.lines.count == 1 && aligned.lines.count == 1)
                    // The ink starts at the recording's origin in every
                    // alignment, and the anchor says where a view puts it.
                    #expect(label.recordedOrigin == 0)
                    let anchored = try #require(label.anchoredLineOrigin)
                    // A drawing into another context places the line itself.
                    let context = GraphicsContext(textSystem: system)
                    label.draw(in: context)
                    let drawn = Double(try #require(context.recording.commands.first).x)
                    for (origin, path) in [(anchored, "anchored"), (drawn, "drawn")] {
                        let placed = origin + natural.lines[0].frame.origin.x
                        let distance = abs(placed - aligned.lines[0].frame.origin.x)
                        #expect(
                            distance < 0.01, "\(text) \(alignment) in \(width) \(path): \(distance)"
                        )
                    }
                }
            }
        }
    }

    /// A line that fills its view starts at the view's origin under every
    /// alignment. Where it lies follows from alignment and direction at
    /// each width, never from where the first width happened to put it. No
    /// width that holds the line draws it again.
    @Test func aLineThatFillsItsViewMovesWhenTheViewGrows() throws {
        let cases: [(Label.Alignment, Bool, Double)] = [
            (.leading, false, 0), (.center, false, 20), (.trailing, false, 40),
            (.leading, true, 40), (.center, true, 20), (.trailing, true, 0),
        ]
        for (alignment, rightToLeft, grown) in cases {
            let label = Label("Value")
            let system = label.uiContext.services.textSystem
            let backend = RecordingBackend()
            backend.inkExtent = Size(width: 42, height: 11)
            backend.rightToLeft = rightToLeft
            system.installBackend(backend)
            label.alignment = alignment
            func origins(_ width: Double) throws -> (anchored: Double, drawn: Double) {
                label.frame = Rect(width: width, height: 20)
                let context = GraphicsContext(textSystem: system)
                label.draw(in: context)
                return (
                    try #require(label.anchoredLineOrigin),
                    Double(try #require(context.recording.commands.first).x)
                )
            }
            // The backend's line is 40 wide.
            #expect(try origins(40) == (0, 0))
            let first = label.cachedRecording
            label.frame = Rect(width: 80, height: 20)
            #expect(!label.needsDisplay)
            #expect(try origins(80) == (grown, grown), "\(alignment) rtl \(rightToLeft)")
            // The backend aligns within whole points, so a fraction past
            // the line also leaves it at the origin.
            #expect(try origins(40.5) == (0, 0))
            #expect(try origins(41) == (grown / 40, grown / 40))
            #expect(label.cachedRecording == first)
            #expect(backend.creationCount == 1)
        }
    }

    @Test func aSingleLineKeepsItsLayoutUntilAWidthTruncatesIt() {
        let label = Label("Value")
        let system = label.uiContext.services.textSystem
        let backend = RecordingBackend()
        backend.inkExtent = Size(width: 42, height: 11)
        system.installBackend(backend)
        func draw(_ width: Double) -> PaintRecording {
            label.frame = Rect(width: width, height: 20)
            label.displayIfNeeded()
            return label.cachedRecording
        }
        // The backend's line is 40 wide. A clipped line holds at any width.
        let first = draw(70)
        #expect(first.anchoring?.widths == 0..<Double.infinity)
        #expect(draw(90) == first)
        #expect(draw(12) == first)
        _ = label.layoutBaselines(for: label.frame.size)
        #expect(label.measure(LayoutConstraints(maxWidth: 25)).height == 10)
        #expect(backend.creationCount == 1)
        label.lineBreakMode = .byTruncatingTail
        let whole = draw(70)
        #expect(whole.anchoring?.widths == 40..<Double.infinity)
        #expect(draw(40) == whole)
        #expect(backend.creationCount == 2)
        #expect(draw(39.99) != whole)
        #expect(backend.creationCount == 3)
        backend.generation += 1
        _ = draw(100)
        #expect(backend.creationCount == 4)
        label.fontSize += 1
        _ = draw(101)
        #expect(backend.creationCount == 5)
    }

    /// A truncated line keeps its layout and its drawing at every width
    /// the backend says cuts it alike, and takes another outside them.
    @Test func aTruncatedLineHoldsAcrossTheWidthsThatCutItAlike() {
        let label = Label("Value")
        let system = label.uiContext.services.textSystem
        let backend = RecordingBackend()
        backend.inkExtent = Size(width: 42, height: 11)
        backend.spans = [20..<28, 28..<36, 36..<48]
        system.installBackend(backend)
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .center
        func draw(_ width: Double) -> PaintRecording {
            label.frame = Rect(width: width, height: 20)
            label.displayIfNeeded()
            return label.cachedRecording
        }
        // The natural line, 40 wide, and the layout for 28 up to 36. Only
        // the width asked for is known of it.
        let cut = draw(30)
        #expect(backend.creationCount == 2 && backend.askCount == 0)
        label.frame = Rect(width: 30.75, height: 20)
        #expect(!label.needsDisplay && backend.askCount == 0)
        // Each other whole width asks the layout once and shapes nothing.
        for width in [35.5, 28, 33] {
            label.frame = Rect(width: width, height: 20)
            #expect(!label.needsDisplay, "\(width)")
            #expect(draw(width) == cut)
            #expect(label.measure(LayoutConstraints(maxWidth: width)).width == Double(Float(width)))
        }
        #expect(backend.creationCount == 2 && backend.askCount == 3)
        label.frame = Rect(width: 33.75, height: 20)
        #expect(!label.needsDisplay && backend.askCount == 3)
        // The line is laid out from its leading edge and placed by the
        // label: half of what 33 whole points leave beside its 40.
        #expect(backend.alignments == [.leading, .leading])
        #expect(label.anchoredLineOrigin == -3.5)
        // A width that cuts the line elsewhere takes another layout, and
        // asking the one drawn again is not needed to find that out twice.
        label.frame = Rect(width: 27.5, height: 20)
        #expect(label.needsDisplay && backend.askCount == 4)
        let narrower = draw(27.5)
        #expect(narrower != cut)
        #expect(backend.creationCount == 3 && backend.askCount == 4)
        // The shared history still holds the wider layout.
        #expect(draw(30) == cut)
        #expect(backend.creationCount == 3)
        // The natural line takes over at the first width that holds it,
        // though the backend cuts the line alike up to 48.
        let last = draw(39)
        #expect(last != cut && backend.creationCount == 4)
        label.frame = Rect(width: 39.5, height: 20)
        #expect(!label.needsDisplay)
        label.frame = Rect(width: 40, height: 20)
        #expect(label.needsDisplay)
        #expect(draw(40).anchoring?.widths == 40..<Double.infinity)
        #expect(backend.creationCount == 4)
        // A width the backend tells nothing about has a layout of its
        // own, for that width alone.
        _ = draw(12)
        #expect(backend.creationCount == 5)
        label.frame = Rect(width: 12.5, height: 20)
        #expect(label.needsDisplay)
    }

    /// Measuring at another width lays out for it and leaves the drawing
    /// with the layout it drew.
    @Test func measuringElsewhereKeepsTheDrawnLayout() {
        let label = Label("Value")
        let backend = RecordingBackend()
        backend.inkExtent = Size(width: 42, height: 11)
        backend.spans = [20..<28, 28..<36]
        label.uiContext.services.textSystem.installBackend(backend)
        label.lineBreakMode = .byTruncatingTail
        label.frame = Rect(width: 30, height: 20)
        label.displayIfNeeded()
        let cut = label.cachedRecording
        _ = label.measure(LayoutConstraints(maxWidth: 22))
        #expect(backend.creationCount == 3)
        label.frame = Rect(width: 34, height: 20)
        #expect(!label.needsDisplay && label.cachedRecording == cut)
        label.frame = Rect(width: 22, height: 20)
        #expect(label.needsDisplay)
    }

    /// Several lines hold their alignment within the width their layout
    /// was made for. A wider view of the same span moves them as a block.
    @Test func severalLinesMoveAsOneBlockAcrossTheirWidths() throws {
        for (alignment, rightToLeft, unit) in [
            (Label.Alignment.leading, false, 0.0), (.center, false, 0.5), (.trailing, false, 1),
            (.leading, true, 1), (.trailing, true, 0),
        ] {
            let label = Label("Value")
            let system = label.uiContext.services.textSystem
            let backend = RecordingBackend()
            backend.inkExtent = Size(width: 42, height: 11)
            backend.rightToLeft = rightToLeft
            backend.spans = [50..<70]
            system.installBackend(backend)
            label.numberOfLines = 2
            label.lineBreakMode = .byWordWrapping
            label.alignment = alignment
            label.frame = Rect(width: 61.5, height: 40)
            let note: Comment = "\(alignment) rtl \(rightToLeft)"
            #expect(try #require(label.anchoredLineOrigin) == unit * 11, note)
            #expect(Double(try #require(label.recordedOrigin)) == 0, note)
            // The lines keep the alignment the backend gave them.
            #expect(backend.alignments.last == alignment.expected, note)
            let first = label.cachedRecording
            label.frame = Rect(width: 50, height: 40)
            #expect(!label.needsDisplay, note)
            #expect(label.anchoredLineOrigin == 0, note)
            #expect(label.cachedRecording == first && backend.creationCount == 1, note)
            // A drawing into another context moves the block the same way.
            label.frame = Rect(width: 69.75, height: 40)
            let context = GraphicsContext(textSystem: system)
            label.draw(in: context)
            #expect(Double(try #require(context.recording.commands.first).x) == unit * 19, note)
            #expect(!label.needsDisplay && backend.creationCount == 1, note)
            label.frame = Rect(width: 70, height: 40)
            #expect(label.needsDisplay, note)
        }
    }

    @Test func aWholeLabelRecordingRequiresPlainStateAndCurrentInk() {
        let label = Label("Value")
        let system = label.uiContext.services.textSystem
        let backend = RecordingBackend()
        system.installBackend(backend)
        label.frame = Rect(width: 100, height: 20)
        label.displayIfNeeded()
        let plain = label.cachedRecording

        let other = Label(label.text)
        other.frame = label.frame
        let transformed = GraphicsContext(textSystem: system)
        transformed.translateBy(x: 7, y: 4)
        other.draw(in: transformed)
        #expect(transformed.recording != plain)
        other.displayIfNeeded()
        #expect(other.cachedRecording == plain)
        other.backgroundColor = Color(1, 0, 0, 1)
        other.displayIfNeeded()
        #expect(other.cachedRecording.commands.count > plain.commands.count)
        other.backgroundColor = nil
        other.displayIfNeeded()
        #expect(other.cachedRecording == plain)
        other.textColor = Color(0, 1, 0, 1)
        other.displayIfNeeded()
        #expect(other.cachedRecording != plain)
        #expect(backend.creationCount == 1)
        label.setNeedsDisplay()
        label.displayIfNeeded()
        #expect(label.cachedRecording == plain)
        backend.generation += 1
        label.setNeedsDisplay()
        label.displayIfNeeded()
        #expect(label.cachedRecording != plain)
        #expect(backend.creationCount == 2)
    }

    @Test func labelHistoryIsBoundedAndExcludesLongOrMultilineText() {
        let context = Application.currentUIContext
        defer { context.labelLayouts = LabelLayouts() }
        context.labelLayouts = LabelLayouts(capacity: 2)
        let backend = RecordingBackend()
        context.services.textSystem.installBackend(backend)
        func measure(_ text: String, lines: Int = 1) {
            let label = Label(text)
            label.numberOfLines = lines
            _ = label.intrinsicContentSize
        }
        for word in ["a", "b", "c", "c", "b"] { measure(word) }
        #expect(backend.creationCount == 3)
        #expect(backend.releaseCount == 1)
        for _ in 0..<2 {
            measure(String(repeating: "x", count: 65))
            measure("b", lines: 2)
        }
        #expect(backend.creationCount == 7)
        measure("a")
        #expect(backend.creationCount == 8)
        #expect(backend.releaseCount == 6)
    }

    @Test func cutsStayWithTheirLineWhenASlotIsReused() throws {
        let context = Application.currentUIContext
        defer { context.labelLayouts = LabelLayouts() }
        context.labelLayouts = LabelLayouts(capacity: 1)
        let backend = RecordingBackend()
        backend.spans = [10..<20, 20..<30, 30..<40]
        backend.inkExtent = Size(width: 42, height: 11)
        context.services.textSystem.installBackend(backend)
        func draw(_ label: Label, _ width: Double) throws -> PaintRecording {
            label.frame = Rect(width: width, height: 20)
            label.displayIfNeeded()
            let recording = label.cachedRecording
            #expect(try #require(recording.textLayouts.first).text == label.text)
            return recording
        }
        let first = Label("First")
        let second = Label("Second")
        first.lineBreakMode = .byTruncatingTail
        second.lineBreakMode = .byTruncatingTail
        _ = try draw(first, 15)
        let cut = try draw(second, 25)
        _ = try draw(first, 25)
        _ = try draw(second, 35)
        let count = backend.creationCount
        #expect(try draw(second, 25) == cut)
        #expect(backend.creationCount == count)
        backend.generation += 1
        second.setNeedsDisplay()
        #expect(try draw(second, 25) != cut)
        #expect(backend.creationCount == count + 2)
    }

    @Test func aLineReclaimsSpaceFromOlderLinesOnReversal() throws {
        let context = Application.currentUIContext
        defer { context.labelLayouts = LabelLayouts() }
        context.labelLayouts = LabelLayouts(capacity: 2)
        let backend = RecordingBackend()
        backend.spans = (1...7).map { Double($0 * 5)..<Double($0 * 5 + 5) }
        backend.inkExtent = Size(width: 42, height: 11)
        context.services.textSystem.installBackend(backend)
        let cold = Label("Cold")
        _ = cold.intrinsicContentSize
        let active = Label("Active")
        active.lineBreakMode = .byTruncatingTail
        func draw(_ width: Int) throws {
            active.frame = Rect(width: Double(width), height: 20)
            active.displayIfNeeded()
            let line = try #require(active.cachedRecording.textLayouts.first)
            #expect(line.text == "Active")
            #expect(line.containerWidth == Double(width))
        }
        var appearances: [Int: PaintAppearance] = [:]
        for width in stride(from: 5, through: 35, by: 5) {
            try draw(width)
            appearances[width] = active.cachedAppearance
        }
        let count = backend.creationCount
        for width in stride(from: 30, through: 5, by: -5) {
            try draw(width)
            #expect(active.cachedAppearance === appearances[width])
        }
        #expect(backend.creationCount == count)
        _ = Label("Cold").intrinsicContentSize
        #expect(backend.creationCount == count + 1)
        withExtendedLifetime(cold) {}
    }

    @Test func registeredInkKeepsTheCreatingBackendAliveAfterReplacement() throws {
        let system = TextSystem()
        let original = RecordingBackend()
        let replacement = RecordingBackend()
        system.installBackend(original)
        var painting: TextLayoutStorage?
        do {
            let layout = TextLayout(text: "Shared", font: Font(pointSize: 13), textSystem: system)
            painting = system.paintingStorage(for: layout)
            #expect(painting != nil)
            #expect(painting === layout.storage)
            system.installBackend(replacement)
            let current = try #require(system.paintingStorage(for: layout))
            #expect(current !== painting)
            #expect(current.isCurrent(in: system))
            #expect(replacement.creationCount == 1)
        }
        #expect(replacement.releaseCount == 1)
        #expect(original.releaseCount == 0)
        withExtendedLifetime(painting) {}
        painting = nil
        #expect(original.releaseCount == 1)
    }

    @Test func sharedLabelHitsProtectReusedLayoutsAcrossEviction() {
        let context = Application.currentUIContext
        defer { context.labelLayouts = LabelLayouts() }
        context.labelLayouts = LabelLayouts(capacity: 3)
        let backend = RecordingBackend()
        context.services.textSystem.installBackend(backend)
        func measure(_ word: String) { _ = Label(word).intrinsicContentSize }

        // Revisit the middle and oldest slots from new labels. The live
        // label still owns the layout the history will evict.
        measure("a")
        measure("b")
        let live = Label("c")
        _ = live.intrinsicContentSize
        for word in ["b", "a", "d", "a", "b"] { measure(word) }
        _ = live.intrinsicContentSize
        #expect(backend.creationCount == 4)
        #expect(backend.releaseCount == 0)
        measure("c")
        #expect(backend.creationCount == 5)
        #expect(backend.releaseCount == 1)

        backend.generation += 1
        for word in ["a", "b", "a", "b"] { measure(word) }
        #expect(backend.creationCount == 7)
        #expect(backend.releaseCount == 4)
        withExtendedLifetime(live) {}
    }

    @Test func oneMeasuredResourceServicesEveryGeometryQuery() throws {
        let system = TextSystem()
        let backend = RecordingBackend()
        system.installBackend(backend)

        var result: TextLayoutResult? = system.layout(
            AttributedText(
                "hello",
                style: TextStyle(font: .systemFont(ofSize: 12))
            ),
            containerWidth: 100,
            paragraphStyle: ParagraphStyle()
        )
        let storage = try #require(result?.storage)

        #expect(storage.glyphPosition(at: Point(x: 3, y: 2))?.utf16Offset == 1)
        #expect(storage.glyphPosition(at: Point(x: 7, y: 2))?.utf16Offset == 1)
        #expect(storage.selectionRects(forUTF16Range: 1..<3)?.count == 1)
        #expect(
            storage.caretGeometry(
                atUTF16Offset: 2,
                affinity: .upstream
            )?.affinity == .upstream)
        #expect(backend.creationCount == 1)
        #expect(backend.glyphQueryCount == 2)
        #expect(backend.selectionQueryCount == 1)
        #expect(backend.releaseCount == 0)

        result = nil
        withExtendedLifetime(storage) {}
        #expect(backend.releaseCount == 0)
    }

    @Test func ownedLayoutReleasesExactlyOnceOnTheMainActor() {
        let system = TextSystem()
        let backend = RecordingBackend()
        system.installBackend(backend)

        do {
            let result = system.layout(
                AttributedText(
                    "hello",
                    style: TextStyle(font: .systemFont(ofSize: 12))
                ),
                containerWidth: nil,
                paragraphStyle: ParagraphStyle()
            )
            #expect(backend.releaseCount == 0)
            withExtendedLifetime(result) {}
        }
        #expect(backend.releaseCount == 1)
    }

    @Test func missingBackendReportsAndUsesDeterministicFallback() {
        let system = TextSystem()
        var issues: [TextSystemIssue] = []
        system.diagnosticHandler = { issues.append($0) }

        let first = system.layout(
            AttributedText(
                "fallback",
                style: TextStyle(font: .systemFont(ofSize: 10))
            ),
            containerWidth: nil,
            paragraphStyle: ParagraphStyle()
        )
        let second = system.layout(
            AttributedText(
                "fallback",
                style: TextStyle(font: .systemFont(ofSize: 10))
            ),
            containerWidth: nil,
            paragraphStyle: ParagraphStyle()
        )

        #expect(first == second)
        #expect(first.usedRect.size.width > 0)
        #expect(issues == [.missingBackend])
    }

    @Test
    func replacingOneContextsBackendDoesNotInvalidateAnotherContext() {
        let firstSystem = TextSystem()
        let secondSystem = TextSystem()
        let firstBackend = RecordingBackend()
        let secondBackend = RecordingBackend()
        firstSystem.installBackend(firstBackend)
        secondSystem.installBackend(secondBackend)

        let firstLayout = TextLayout(
            text: "first",
            font: .systemFont(ofSize: 12),
            textSystem: firstSystem)
        let secondLayout = TextLayout(
            text: "second",
            font: .systemFont(ofSize: 12),
            textSystem: secondSystem)

        firstSystem.installBackend(RecordingBackend())

        _ = firstLayout.glyphPosition(
            at: Point(x: 4, y: 2),
            in: firstSystem)
        _ = secondLayout.glyphPosition(
            at: Point(x: 4, y: 2),
            in: secondSystem)

        #expect(firstBackend.glyphQueryCount == 0)
        #expect(secondBackend.glyphQueryCount == 1)
    }

    @Test
    func aLayoutReleasesThroughItsCreatingBackendAfterReplacement() {
        let system = TextSystem()
        let creatingBackend = RecordingBackend()
        system.installBackend(creatingBackend)

        do {
            let layout = TextLayout(
                text: "owned",
                font: .systemFont(ofSize: 12),
                textSystem: system)
            system.installBackend(RecordingBackend())
            withExtendedLifetime(layout) {}
            #expect(creatingBackend.releaseCount == 0)
        }

        #expect(creatingBackend.releaseCount == 1)
    }
}

extension Label {
    /// Where the label's recording starts its first command, after any
    /// pending display.
    fileprivate var recordedOrigin: Float? {
        displayIfNeeded()
        return cachedRecording.commands.first?.x
    }

    /// Where a view of the label's width places its anchored text; nil when
    /// the drawing is not anchored.
    fileprivate var anchoredLineOrigin: Double? {
        displayIfNeeded()
        return cachedRecording.anchoring?.anchor.origin(in: Double(frame.size.width))
    }
}

extension Label.Alignment {
    /// The alignment a backend is asked for when it places the lines.
    fileprivate var expected: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
