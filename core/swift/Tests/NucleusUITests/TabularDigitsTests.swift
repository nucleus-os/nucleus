import NucleusTextBackend
import NucleusUI
import Testing

/// `FontDescriptor.tabularDigits` lays digits out on the OpenType `tnum`
/// feature: every digit takes the same advance, so changing numbers keep their
/// width.
@MainActor
@Suite struct TabularDigitsTests {
    private let digits = (0...9).map { String(repeating: "\($0)", count: 8) }

    private func widths(tabular: Bool, in system: TextSystem) -> [Double] {
        let font = Font(pointSize: 20, tabularDigits: tabular)
        return digits.map { system.measureWidth($0, font: font) }
    }

    @Test func tabularDigitsShareOneAdvance() throws {
        let system = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))

        let tabular = widths(tabular: true, in: system)

        #expect(tabular.allSatisfy { $0 > 0 })
        let widest = try #require(tabular.max())
        let narrowest = try #require(tabular.min())
        #expect(widest - narrowest < 0.01, "tabular widths \(tabular)")
        #if os(macOS)
        // The macOS system font's default digits are proportional, so the
        // feature is what equalizes them. The Linux test image's default
        // font already has tabular digits, so there the spread is zero
        // with or without the feature.
        let proportional = widths(tabular: false, in: system)
        let proportionalSpread =
            (proportional.max() ?? 0) - (proportional.min() ?? 0)
        #expect(proportionalSpread > 1, "proportional widths \(proportional)")
        #endif
    }

    @Test func theFeatureIsPartOfTheFontsIdentity() {
        var font = Font(pointSize: 13)
        #expect(!font.tabularDigits)
        font.tabularDigits = true
        #expect(font.descriptor.tabularDigits)
        #expect(font != Font(pointSize: 13))
    }
}
