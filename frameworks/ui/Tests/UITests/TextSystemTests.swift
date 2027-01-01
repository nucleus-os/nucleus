import TextBackend
import UITestSupport
import Testing

@testable import NucleusUI

@MainActor
@Suite(.uiContext) struct TextSystemTests {
    final class RecordingBackend: TextLayoutBackend {
        var generation: UInt64 = 1
        var creationCount = 0
        var inkExtent = Size.zero
        var rightToLeft = false
        var retainCount = 0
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

        func retainLayout(_ handle: TextLayoutHandle) {
            retainCount += 1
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
        #expect(first.anchoredAbove == 0)
        #expect(draw(90) == first)
        #expect(draw(12) == first)
        _ = label.layoutBaselines(for: label.frame.size)
        #expect(label.measure(LayoutConstraints(maxWidth: 25)).height == 10)
        #expect(backend.creationCount == 1)
        label.lineBreakMode = .byTruncatingTail
        let whole = draw(70)
        #expect(whole.anchoredAbove == 40)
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

    @Test func sharedLabelHitsProtectReusedLayoutsAcrossEviction() {
        let context = Application.currentUIContext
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

    /// Where a view of the label's width places its anchored line; nil when
    /// the drawing is not anchored.
    fileprivate var anchoredLineOrigin: Double? {
        displayIfNeeded()
        return cachedRecording.anchoring?.anchor.origin(in: Double(frame.size.width))
    }
}
