import TextBackend
import Testing

@testable import BitmeadowUI

/// A text system's measurer lays text out off the main actor exactly as the
/// system lays it out on it.
@MainActor
@Suite struct TextMeasurerTests {
    private struct Case: Sendable {
        let text: AttributedText
        let containerWidth: Double?
        let paragraphStyle: ParagraphStyle
    }

    private static let cases: [Case] = {
        let body = "The quick brown fox jumps over the lazy dog, twice over."
        var cases: [Case] = []
        for (pointSize, weight, lineHeight) in [
            (Float(12), Font.Weight.regular, Double?.none),
            (14, .bold, 22),
            (20, .regular, 30),
        ] {
            for width in [Double?.none, 120, 61.5] {
                for maximumLineCount in [0, 1, 2] {
                    let style = TextStyle(
                        font: Font(pointSize: pointSize, weight: weight), lineHeight: lineHeight)
                    let mixed = AttributedText(runs: [
                        TextRun(text: "Mixed ", style: style),
                        TextRun(
                            text: body,
                            style: TextStyle(
                                font: Font(pointSize: pointSize + 4, slant: .italic),
                                letterSpacing: 1)),
                    ])
                    cases.append(
                        Case(
                            text: mixed, containerWidth: width,
                            paragraphStyle: ParagraphStyle(
                                lineBreakMode: .byWordWrapping,
                                maximumLineCount: maximumLineCount)))
                    cases.append(
                        Case(
                            text: AttributedText(body, style: style), containerWidth: width,
                            paragraphStyle: ParagraphStyle(
                                alignment: .center, lineBreakMode: .byTruncatingTail,
                                maximumLineCount: maximumLineCount)))
                }
            }
        }
        return cases
    }()

    private func skiaTextSystem() throws -> TextSystem {
        let system = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))
        return system
    }

    @Test func measuringOffTheMainActorAgreesWithLayoutOnIt() async throws {
        let system = try skiaTextSystem()
        let measurer = try #require(system.measurer)
        let cases = Self.cases
        let measured = await Task.detached {
            cases.map {
                measurer.measure(
                    $0.text, containerWidth: $0.containerWidth, paragraphStyle: $0.paragraphStyle)
            }
        }.value
        for (index, entry) in cases.enumerated() {
            let layout = TextLayout(
                attributedText: entry.text, containerWidth: entry.containerWidth,
                paragraphStyle: entry.paragraphStyle, textSystem: system)
            let measurement = try #require(measured[index])
            #expect(measurement.usedRect == layout.usedRect, "case \(index)")
            #expect(measurement.lines == layout.lines, "case \(index)")
            #expect(
                measurement.didExceedMaximumLineCount == layout.didExceedMaximumLineCount,
                "case \(index)")
        }
    }

    @Test func reflowAcrossTheSingleLineBoundaryPreservesSourceAndInk() throws {
        let system = try skiaTextSystem()
        let measurer = try #require(system.measurer)
        let text = String(repeating: "café 👩‍🔬 שלום ", count: 6) + "end"
        let runs = [TextRun(text: text, font: Font(pointSize: 14))]
        let source = AttributedText(runs: runs)
        var layout = TextLayout(
            runs: runs, lineBreakMode: .byWordWrapping, numberOfLines: 0, textSystem: system)
        let original = layout.lines
        #expect(original.count == 1)
        for width in [42.0, 2048, 42, 2048] {
            layout = layout.spanning(width, in: system)
            let measured = try #require(
                measurer.measure(
                    source, containerWidth: layout.containerWidth,
                    paragraphStyle: layout.paragraphStyle))
            #expect(layout.lines == measured.lines)
            #expect(layout.usedRect == measured.usedRect)
            let fresh = TextLayout(
                runs: runs, containerWidth: layout.containerWidth, lineBreakMode: .byWordWrapping,
                numberOfLines: 0, textSystem: system)
            let ink = try #require(layout.storage).inkExtent
            #expect(ink == fresh.storage?.inkExtent)
            if width == 42 {
                #expect(layout.lines.count > 8)
            } else {
                #expect(layout.lines == original)
                #expect(layout.lines.first?.sourceUTF16Range == 0..<text.utf16.count)
            }
        }
    }

    @Test func measuringFromManyTasksAtOnceAgrees() async throws {
        let system = try skiaTextSystem()
        let measurer = try #require(system.measurer)
        let cases = Self.cases
        let expected = cases.map {
            measurer.measure(
                $0.text, containerWidth: $0.containerWidth, paragraphStyle: $0.paragraphStyle)
        }
        let results = await withTaskGroup(of: [TextMeasurement?].self) { group in
            for _ in 0..<8 {
                group.addTask {
                    cases.map {
                        measurer.measure(
                            $0.text, containerWidth: $0.containerWidth,
                            paragraphStyle: $0.paragraphStyle)
                    }
                }
            }
            var results: [[TextMeasurement?]] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        #expect(results.count == 8)
        for result in results {
            #expect(result == expected)
        }
    }

    @Test func emptyTextMeasuresAsNothingInItsContainer() throws {
        let measurer = try #require(try skiaTextSystem().measurer)
        let measurement = measurer.measure(
            AttributedText(runs: []), containerWidth: 80, paragraphStyle: ParagraphStyle())
        #expect(measurement?.usedRect == Rect(x: 0, y: 0, width: 80, height: 0))
        #expect(measurement?.lines.isEmpty == true)
    }
}
