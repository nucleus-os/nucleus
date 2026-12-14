import NucleusGraphics
import Foundation
import NucleusRenderer
import Testing

@testable import NucleusCompositorRendererLinux

/// EDIDs as monitors send them, built byte by byte: an EDID 1.4 base block
/// and, for HDR, a CTA-861 extension with colorimetry and HDR static
/// metadata blocks.
private enum EdidFixture {
    /// The base block's chromaticity encoding: ten bits per coordinate.
    static func encoded(_ value: Double) -> Int { Int((value * 1024).rounded()) }

    /// The coordinate a ten-bit chromaticity code stands for.
    static func decoded(_ value: Double) -> Double { Double(encoded(value)) / 1024 }

    static func base(
        primaries: DisplayPrimaries, gamma: Double, extensions: UInt8 = 0
    ) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 128)
        block[0...7] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
        // Manufacturer "NUC", product 0x1234, serial 42, week 1 of 2025.
        let manufacturer = (14 << 10) | (21 << 5) | 3
        block[8] = UInt8(manufacturer >> 8)
        block[9] = UInt8(manufacturer & 0xFF)
        block[10] = 0x34
        block[11] = 0x12
        block[12] = 42
        block[16] = 1
        block[17] = 35
        block[18] = 1
        block[19] = 4
        // Digital input, eight bits per color, DisplayPort.
        block[20] = 0xA5
        block[21] = 53
        block[22] = 30
        block[23] = UInt8((gamma * 100).rounded() - 100)
        // RGB 4:4:4; the preferred timing is native.
        block[24] = 0x02
        let codes = [
            primaries.red.x, primaries.red.y, primaries.green.x, primaries.green.y,
            primaries.blue.x, primaries.blue.y, primaries.white.x, primaries.white.y,
        ].map(encoded)
        func low(_ index: Int) -> Int { codes[index] & 0x3 }
        block[25] = UInt8((low(0) << 6) | (low(1) << 4) | (low(2) << 2) | low(3))
        block[26] = UInt8((low(4) << 6) | (low(5) << 4) | (low(6) << 2) | low(7))
        for index in 0..<8 { block[27 + index] = UInt8(codes[index] >> 2) }
        for index in 0..<8 {
            block[38 + index * 2] = 0x01
            block[39 + index * 2] = 0x01
        }
        // 1920x1080 at 60 Hz, then the name and serial descriptors and a
        // dummy one.
        block[54..<72] = [
            0x02, 0x3A, 0x80, 0x18, 0x71, 0x38, 0x2D, 0x40, 0x58, 0x2C, 0x45, 0x00, 0x0F, 0x28,
            0x21, 0x00, 0x00, 0x1E,
        ]
        block[72..<90] = descriptor(0xFC, "Fixture")
        block[90..<108] = descriptor(0xFF, "SN0042")
        block[108..<126] = [0x00, 0x00, 0x00, 0x10] + ArraySlice(repeating: 0, count: 14)
        block[126] = extensions
        block[127] = checksum(block)
        return block
    }

    static func descriptor(_ tag: UInt8, _ text: String) -> ArraySlice<UInt8> {
        var bytes: [UInt8] = [0x00, 0x00, 0x00, tag, 0x00]
        var payload = Array(text.utf8.prefix(13))
        if payload.count < 13 { payload.append(0x0A) }
        while payload.count < 13 { payload.append(0x20) }
        bytes += payload
        return ArraySlice(bytes)
    }

    /// A CTA-861 extension advertising BT.2020 RGB colorimetry and HDR static
    /// metadata with PQ, the given luminance codes, and SDR.
    static func ctaHDR10(maxLuminanceCode: UInt8, frameAverageCode: UInt8, minLuminanceCode: UInt8)
        -> [UInt8]
    {
        var block = [UInt8](repeating: 0, count: 128)
        block[0] = 0x02
        block[1] = 0x03
        let colorimetry: [UInt8] = [0xE3, 0x05, 0x80, 0x00]
        let hdr: [UInt8] = [
            0xE6, 0x06, 0x05, 0x01, maxLuminanceCode, frameAverageCode, minLuminanceCode,
        ]
        let blocks = colorimetry + hdr
        block[2] = UInt8(4 + blocks.count)
        block[4..<(4 + blocks.count)] = ArraySlice(blocks)
        block[127] = checksum(block)
        return block
    }

    static func checksum(_ block: [UInt8]) -> UInt8 {
        let sum = block[0..<127].reduce(0) { ($0 + Int($1)) & 0xFF }
        return UInt8((256 - sum) & 0xFF)
    }

    /// The HDR static metadata block's luminance decodings, per CTA-861-H.
    static func maxLuminance(_ code: UInt8) -> Double { 50 * pow(2, Double(code) / 32) }
    static func minLuminance(_ code: UInt8, max: Double) -> Double {
        max * pow(Double(code) / 255, 2) / 100
    }
}

private func expectClose(
    _ actual: Chromaticity?, _ expected: Chromaticity,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let x = EdidFixture.decoded(expected.x)
    let y = EdidFixture.decoded(expected.y)
    #expect(
        actual.map { abs($0.x - x) < 1e-6 && abs($0.y - y) < 1e-6 } == true,
        "\(String(describing: actual)) is not \(x),\(y)", sourceLocation: sourceLocation)
}

@Suite struct DrmConnectorDescriptionTests {
    private func describe(_ edid: [UInt8], properties: [DrmPropertyEntry] = [])
        -> DrmConnectorDescription
    {
        DrmConnectorDescription(
            connectorType: 10, connectorTypeIndex: 1, edid: edid, properties: properties)
    }

    @Test func anSRGBMonitorReportsItsPrimariesAndGamma() {
        let description = describe(EdidFixture.base(primaries: .sRGB, gamma: 2.2))
        #expect(description.name == "DP-1")
        #expect(description.model == "Fixture")
        #expect(description.serial == "SN0042")
        let color = description.color
        #expect(color.edidFailure == nil, "\(color.edidFailure ?? "")")
        expectClose(color.primaries?.red, DisplayPrimaries.sRGB.red)
        expectClose(color.primaries?.green, DisplayPrimaries.sRGB.green)
        expectClose(color.primaries?.blue, DisplayPrimaries.sRGB.blue)
        expectClose(color.primaries?.white, DisplayPrimaries.sRGB.white)
        #expect(color.gamma.map { abs($0 - 2.2) < 1e-6 } == true)
        #expect(!color.supportsPQ && !color.supportsBT2020 && !color.supportsHDR10)

        let state = OutputColorState(facts: color, profile: nil)
        #expect(state.source == .edid)
        #expect(state.transfer == .gamma(color.gamma!))
        #expect(state.luminance == .sRGBReference)
        #expect(state.maxBitsPerComponent == 8)
    }

    @Test func aWideGamutMonitorReportsItsWiderPrimaries() {
        let color = describe(EdidFixture.base(primaries: .displayP3, gamma: 2.2)).color
        expectClose(color.primaries?.red, DisplayPrimaries.displayP3.red)
        expectClose(color.primaries?.green, DisplayPrimaries.displayP3.green)
        let state = OutputColorState(facts: color, profile: nil)
        #expect(state.source == .edid)
        #expect(state.primaries == color.primaries)
    }

    @Test func anHDR10MonitorOnAnHDRConnectorCanRunHDR10() {
        let edid =
            EdidFixture.base(primaries: .bt2020, gamma: 2.2, extensions: 1)
            + EdidFixture.ctaHDR10(
                maxLuminanceCode: 138, frameAverageCode: 115, minLuminanceCode: 64)
        let properties = [
            DrmPropertyEntry(id: 1, value: 8, name: "max bpc", range: 6...12),
            DrmPropertyEntry(
                id: 2, value: 0, name: "Colorspace",
                enums: ["Default", "BT709_YCC", "BT2020_RGB", "BT2020_YCC"].enumerated().map {
                    DrmEnumValue(name: $1, value: UInt64($0))
                }),
            DrmPropertyEntry(id: 3, value: 0, name: "HDR_OUTPUT_METADATA"),
        ]
        let color = describe(edid, properties: properties).color
        #expect(color.edidFailure == nil, "\(color.edidFailure ?? "")")
        #expect(color.supportsPQ)
        #expect(!color.supportsHLG)
        #expect(color.supportsBT2020)
        let max = EdidFixture.maxLuminance(138)
        #expect(abs(color.desiredMaxLuminance - max) < 0.01, "\(color.desiredMaxLuminance)")
        #expect(
            abs(color.desiredMaxFrameAverageLuminance - EdidFixture.maxLuminance(115)) < 0.01)
        #expect(
            abs(color.desiredMinLuminance - EdidFixture.minLuminance(64, max: max)) < 0.001,
            "\(color.desiredMinLuminance)")
        #expect(color.maxBitsPerComponent == 6...12)
        #expect(color.supportsHDR10)

        let state = OutputColorState(facts: color, profile: nil)
        #expect(state.supportsHDR10)
        #expect(state.maxBitsPerComponent == 12)
        #expect(abs(state.luminance.maximum - max) < 0.01)
        #expect(state.luminance.referenceWhite == 80)
    }

    @Test func anHDRMonitorOnAConnectorWithoutHDRMetadataCannotRunHDR10() {
        let edid =
            EdidFixture.base(primaries: .bt2020, gamma: 2.2, extensions: 1)
            + EdidFixture.ctaHDR10(
                maxLuminanceCode: 138, frameAverageCode: 115, minLuminanceCode: 64)
        let color = describe(edid).color
        #expect(color.supportsPQ && color.supportsBT2020)
        #expect(!color.supportsHDR10)
    }

    @Test func anEDIDThatIsNotOneIsNamedAndLeavesTheOutputSRGB() {
        var edid = EdidFixture.base(primaries: .displayP3, gamma: 2.2)
        edid[0] = 0x42
        let description = describe(edid)
        #expect(description.color.edidFailure?.contains("not a valid EDID") == true)
        #expect(description.color.primaries == nil)
        #expect(OutputColorState(facts: description.color, profile: nil) == .sRGBDefault)
    }

    @Test func aMalformedExtensionIsNamedWhileTheBaseBlockStillCharacterizes() {
        var cta = EdidFixture.ctaHDR10(
            maxLuminanceCode: 138, frameAverageCode: 115, minLuminanceCode: 64)
        cta[127] &+= 1
        let edid = EdidFixture.base(primaries: .displayP3, gamma: 2.2, extensions: 1) + cta
        let color = describe(edid).color
        #expect(color.edidFailure?.isEmpty == false, "a checksum error must be named")
        expectClose(color.primaries?.red, DisplayPrimaries.displayP3.red)
    }

    @Test func theSummaryNamesWhatCharacterizesTheOutput() {
        #expect(
            OutputColorState.sRGBDefault.summary
                == "sRGB default: primaries R 0.6400,0.3300 G 0.3000,0.6000 B 0.1500,0.0600 "
                + "white 0.3127,0.3290, sRGB, 0.00–80 cd/m² white 80, up to 8 bpc")
        let edid =
            EdidFixture.base(primaries: .bt2020, gamma: 2.2, extensions: 1)
            + EdidFixture.ctaHDR10(
                maxLuminanceCode: 138, frameAverageCode: 115, minLuminanceCode: 64)
        let properties = [
            DrmPropertyEntry(id: 1, value: 8, name: "max bpc", range: 6...12),
            DrmPropertyEntry(
                id: 2, value: 0, name: "Colorspace",
                enums: [DrmEnumValue(name: "BT2020_RGB", value: 9)]),
            DrmPropertyEntry(id: 3, value: 0, name: "HDR_OUTPUT_METADATA"),
        ]
        let summary = OutputColorState(
            facts: describe(edid, properties: properties).color, profile: nil
        )
        .summary
        #expect(summary.hasPrefix("EDID: primaries R 0.7080,0.2920"), "\(summary)")
        #expect(
            summary.hasSuffix(
                "gamma 2.20, 0.63–993 cd/m² white 80, up to 12 bpc, HDR10 capable"),
            "\(summary)")
    }

    @Test func noEDIDLeavesTheDisplayUnreported() {
        let description = describe(
            [], properties: [DrmPropertyEntry(id: 1, value: 10, name: "max bpc", range: 8...10)])
        #expect(description.make.isEmpty)
        #expect(description.color.primaries == nil)
        #expect(description.color.edidFailure == nil)
        let state = OutputColorState(facts: description.color, profile: nil)
        #expect(state.source == .sRGBDefault)
        #expect(state.maxBitsPerComponent == 10)
    }
}
