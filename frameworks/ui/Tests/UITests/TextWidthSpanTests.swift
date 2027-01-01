import TextBackend
import Testing

@testable import BitmeadowUI

/// A layout that spans its widths tells which container widths break and
/// truncate the text as it does. Each claim is checked against a fresh
/// layout made for that width alone.
@MainActor
@Suite struct TextWidthSpanTests {
    private nonisolated static let texts = [
        "The quick brown fox jumps over the lazy dog",
        "one  two   three\nfour five",
        "Pneumonoultramicroscopic silicovolcanoconiosis x",
        "non\u{a0}breaking\u{a0}spaces and more words",
        "سلام عليكم ورحمة الله abc def",
        "שלום עולם, hello world",
        "漢字仮名交じり文の行分割を試す",
        "A👩‍🔬B 👨‍👩‍👧‍👦 flags 🇯🇵🇫🇷 end",
        "trailing spaces   ",
        "a\n\nb",
    ]

    private static let styles: [(LineBreakMode, lines: Int)] = [
        (.byWordWrapping, 0), (.byWordWrapping, 1), (.byWordWrapping, 2),
        (.byCharacterWrapping, 0), (.byClipping, 3),
        (.byTruncatingTail, 1), (.byTruncatingTail, 2),
        (.byTruncatingHead, 1), (.byTruncatingMiddle, 1),
    ]

    /// What a width decides: the lines without where alignment puts them.
    private struct Breaks: Equatable {
        var lines: [TextLayoutLine]
        var exceeded: Bool
        var height: Double

        init(_ layout: TextLayout) {
            lines = layout.lines.map { line in
                var line = line
                line.frame.origin.x = 0
                return line
            }
            exceeded = layout.didExceedMaximumLineCount
            height = layout.usedRect.size.height
        }
    }

    /// Each handle keeps its own ink and line metrics, even while a later
    /// layout or a width probe changes the shared paragraph's current lines.
    @Test(arguments: texts.indices)
    func reflowPreservesEarlierLayouts(text index: Int) throws {
        let system = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))
        let runs = [TextRun(text: Self.texts[index], font: Font(pointSize: 13))]
        for (mode, lines) in Self.styles {
            func natural() -> TextLayout {
                TextLayout(
                    runs: runs, alignment: .center, lineBreakMode: mode,
                    numberOfLines: lines, textSystem: system)
            }
            var prior = natural()
            var held = [(prior, natural())]
            for width in [87.25, 26, 109, 0.5, 47, 87.25] {
                let fresh = TextLayout(
                    runs: runs, spanning: width, alignment: .center, lineBreakMode: mode,
                    numberOfLines: lines, textSystem: system)
                prior = prior.spanning(width, in: system)
                #expect(prior == fresh)
                #expect(prior.widths == fresh.widths)
                #expect(prior.storage?.inkExtent == fresh.storage?.inkExtent)
                held.append((prior, fresh))
            }
            let range = 0..<Self.texts[index].utf16.count
            for (layout, fresh) in held.reversed() {
                for width in [71.0, 125, 32] {
                    #expect(
                        layout.holds(containerWidth: width, in: system)
                            == fresh.holds(containerWidth: width, in: system))
                }
                let point = Point(x: 21, y: 17)
                #expect(
                    layout.glyphPosition(at: point, in: system)
                        == fresh.glyphPosition(at: point, in: system))
                #expect(
                    layout.selectionRects(forUTF16Range: range, in: system)
                        == fresh.selectionRects(forUTF16Range: range, in: system))
            }
        }
    }

    /// Lay the text out to span every whole width in turn, and ask each
    /// layout about the widths around its own. A width it holds gives its
    /// lines when laid out alone, and is given an equal layout when it
    /// asks for one itself, so no order of widths shows different text.
    @Test(arguments: texts.indices)
    func aLayoutHoldsOnlyWidthsThatAreGivenAnEqualLayout(text index: Int) throws {
        let system = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))
        let runs = [TextRun(text: Self.texts[index], font: Font(pointSize: 13))]
        let natural = TextLayout(runs: runs, textSystem: system).usedRect.size.width
        let limit = Int(natural.rounded(.up)) + 24
        for (mode, lines) in Self.styles {
            // Alignment moves lines only where there are several.
            for alignment in lines == 1 ? [TextAlignment.leading] : [.leading, .center] {
                func exact(_ width: Int) -> TextLayout {
                    TextLayout(
                        runs: runs, containerWidth: Double(width), alignment: alignment,
                        lineBreakMode: mode, numberOfLines: lines, textSystem: system)
                }
                func spanning(_ width: Double) -> TextLayout {
                    TextLayout(
                        runs: runs, spanning: width, alignment: alignment, lineBreakMode: mode,
                        numberOfLines: lines, textSystem: system)
                }
                func same(_ a: TextLayout, _ b: TextLayout) -> Bool {
                    a.containerWidth == b.containerWidth && a.lines == b.lines
                        && a.usedRect == b.usedRect
                        && a.didExceedMaximumLineCount == b.didExceedMaximumLineCount
                }
                let fresh = (0...limit).map { $0 == 0 ? nil : Breaks(exact($0)) }
                let spanned = (0...limit).map { $0 == 0 ? nil : spanning(Double($0)) }
                var held = 0
                var missed = 0
                var firstMiss = ""
                for width in 1...limit {
                    let note: Comment = "\(mode) lines \(lines) \(alignment) width \(width)"
                    let layout = try #require(spanned[width])
                    let widths = try #require(layout.widths, note)
                    let made = try #require(layout.containerWidth, note)
                    try #require(made >= 1 && made == made.rounded(.down), note)
                    try #require(widths.contains(Double(width)), note)
                    // It has the lines its width gives, laid out as the
                    // width it was made for lays them out.
                    #expect(Breaks(layout) == fresh[width], note)
                    let own = exact(Int(made))
                    #expect(layout.lines == own.lines && layout.usedRect == own.usedRect, note)
                    // A fraction of a point asks for the same layout.
                    #expect(same(spanning(Double(width) + 0.5), layout), note)
                    for other in 1...limit
                    where other != width && (abs(other - width) <= 48 || other % 7 == 0) {
                        let alike = fresh[other] == fresh[width]
                        guard layout.holds(containerWidth: Double(other) + 0.25, in: system) else {
                            // A layout that can be asked refuses no wider
                            // container that breaks the text alike. One
                            // too narrow for any text on a line may: what
                            // the backend tried to fit there differs, and
                            // shows nothing.
                            if alike, Double(other) >= made, layout.storage?.asksWidths == true,
                                layout.lines.allSatisfy({ $0.frame.size.width > 0 })
                            {
                                missed += 1
                                if firstMiss.isEmpty {
                                    firstMiss = "\(width) for \(made) refuses \(other)"
                                }
                            }
                            continue
                        }
                        held += 1
                        if !alike {
                            Issue.record("\(note) holds \(other), which breaks apart")
                            break
                        }
                        if let given = spanned[other], !same(given, layout) {
                            Issue.record(
                                "\(note) made for \(made) holds \(other), which is given one for \(String(describing: given.containerWidth))"
                            )
                            break
                        }
                    }
                    // Asking leaves the retained text broken for the last
                    // width asked. The layout's own queries still answer
                    // for the width it was made for.
                    let all = 0..<layout.text.utf16.count
                    #expect(
                        layout.selectionRects(forUTF16Range: all, in: system)
                            == own.selectionRects(forUTF16Range: all, in: system), note)
                }
                #expect(missed == 0, "\(mode) lines \(lines) missed \(missed): \(firstMiss)")
                // Plain words break alike at many widths.
                if index == 0 {
                    #expect(held > limit, "\(mode) lines \(lines) held \(held)")
                }
            }
        }
    }

    /// A width below one whole point holds no whole point to lay out
    /// within, and spans nothing.
    @Test func aWidthBelowOnePointSpansNothing() throws {
        let system = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))
        let layout = TextLayout(
            runs: [TextRun(text: "two words", font: Font(pointSize: 13))], spanning: 0.5,
            alignment: .leading, lineBreakMode: .byWordWrapping, numberOfLines: 0,
            textSystem: system)
        #expect(layout.widths == nil)
        #expect(layout.containerWidth == 0.5)
    }

    /// An ellipsis at the head or in the middle keeps what fits the whole
    /// points of the width, which are all that the line is laid out within.
    @Test func aTruncatedLineFitsTheWholePointsOfItsWidth() throws {
        let system = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))
        let runs = [TextRun(text: "a rather long line of words", font: Font(pointSize: 13))]
        for mode in [LineBreakMode.byTruncatingHead, .byTruncatingMiddle] {
            for tenths in 300..<1200 {
                let width = Double(tenths) / 10
                let layout = TextLayout(
                    runs: runs, containerWidth: width, lineBreakMode: mode, numberOfLines: 1,
                    textSystem: system)
                let line = try #require(layout.lines.first)
                #expect(line.frame.size.width <= width.rounded(.down), "\(mode) \(width)")
                // The whole truncated text is on the line.
                #expect(line.sourceUTF16Range.upperBound == line.endIncludingNewline)
                #expect(!layout.didExceedMaximumLineCount, "\(mode) \(width)")
            }
        }
    }
}
