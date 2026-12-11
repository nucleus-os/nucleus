import NucleusCompositorDrmC
import Testing

@testable import NucleusCompositorRendererLinux
@testable import NucleusRenderer

// scanout intersection + IN_FORMATS blob parsing — all hardware-independent. The
// fixture's best-effort real-KMS exercise (which asserted nothing) is dropped.
@Suite struct DrmFormatsTests {
    /// Build a synthetic IN_FORMATS blob: `formats` listed, then one modifier
    /// entry whose bitmask covers all of them with `modifier`.
    static func synthBlob(formats: [UInt32], modifier: UInt64) -> [UInt8] {
        var out: [UInt8] = []
        func putU32(_ v: UInt32) {
            for i in 0..<4 { out.append(UInt8((v >> (8 * UInt32(i))) & 0xff)) }
        }
        func putU64(_ v: UInt64) {
            for i in 0..<8 { out.append(UInt8((v >> (8 * UInt64(i))) & 0xff)) }
        }
        let headerLen = 24
        let formatsOffset = headerLen
        let modifiersOffset = headerLen + formats.count * 4
        putU32(1)
        putU32(0)
        putU32(UInt32(formats.count))
        putU32(UInt32(formatsOffset))
        putU32(1)
        putU32(UInt32(modifiersOffset))
        for f in formats { putU32(f) }
        var mask: UInt64 = 0
        for i in 0..<formats.count { mask |= (UInt64(1) << i) }
        putU64(mask)
        putU32(0)
        putU32(0)
        putU64(modifier)
        return out
    }

    @Test func formatModifierModel() {
        var layouts = FormatModifiers()
        layouts.add(drmFormatModInvalid)
        #expect(layouts.implicit && layouts.modifiers.isEmpty)
        layouts.add(0x100)
        layouts.add(0x100)
        layouts.add(0x200)
        #expect(layouts.modifiers == [0x100, 0x200])
        #expect(layouts.contains(drmFormatModInvalid))

        // Every format a plane lists is kept, not only the ones Nucleus renders.
        let xrgb2101010: UInt32 = 0x3033_5258
        var set = FormatSet()
        #expect(set.get(drmFormatXRGB8888) == nil)
        set.add(xrgb2101010, 0x300)
        set.add(drmFormatXRGB8888, drmFormatModInvalid)
        #expect(set.supportsFormatModifier(xrgb2101010, 0x300))
        #expect(set.supportsFormatModifier(drmFormatXRGB8888, drmFormatModInvalid))
        #expect(!set.supportsFormatModifier(drmFormatXRGB8888, 0x300))
        #expect(!set.supportsFormatModifier(0xdead_beef, drmFormatModInvalid))
    }

    @Test func scanoutAllocatesFromTheSharedModifiersInPlaneOrder() throws {
        var plane = FormatSet()
        plane.add(drmFormatXRGB8888, 0x300)
        plane.add(drmFormatXRGB8888, 0x100)
        plane.add(drmFormatXRGB8888, 0x200)
        plane.add(drmFormatXRGB8888, drmFormatModInvalid)
        let renderTarget = FormatSet([
            (drmFormatXRGB8888, 0x200),
            (drmFormatXRGB8888, 0x300),
            (drmFormatXRGB8888, 0x999),
        ])
        let choice = try selectScanoutFormat(plane: plane, renderTarget: renderTarget)
        #expect(choice == ScanoutFormat(format: drmFormatXRGB8888, modifiers: [0x300, 0x200]))
    }

    @Test func scanoutFallsBackToTheNextPreferredFormat() throws {
        var plane = FormatSet()
        plane.add(drmFormatXRGB8888, 0x100)
        plane.add(drmFormatABGR2101010, 0x5)
        let renderTarget = FormatSet([
            (drmFormatXRGB8888, 0x999),
            (drmFormatABGR2101010, 0x5),
        ])
        #expect(
            try selectScanoutFormat(plane: plane, renderTarget: renderTarget)
                == ScanoutFormat(format: drmFormatABGR2101010, modifiers: [0x5]))
    }

    @Test func aTenBitLinkScansOutTenBitsAndAnEightBitLinkEight() throws {
        var plane = FormatSet()
        plane.add(drmFormatXRGB8888, 0x5)
        plane.add(drmFormatABGR2101010, 0x5)
        let renderTarget = FormatSet([(drmFormatXRGB8888, 0x5), (drmFormatABGR2101010, 0x5)])
        #expect(
            try selectScanoutFormat(
                plane: plane, renderTarget: renderTarget, linkBitsPerComponent: 12
            ).format
                == drmFormatABGR2101010)
        #expect(
            try selectScanoutFormat(
                plane: plane, renderTarget: renderTarget, linkBitsPerComponent: 8
            ).format
                == drmFormatXRGB8888)
    }

    @Test func aPlaneOnAnotherDeviceScansOutALinearCopyOfTheGPUsOwnImage() throws {
        var plane = FormatSet()
        plane.add(drmFormatXRGB8888, drmFormatModLinear)
        plane.add(drmFormatXRGB8888, drmFormatModInvalid)
        let renderTarget = FormatSet([(drmFormatXRGB8888, 0x300), (drmFormatXRGB8888, 0x200)])
        let copyDestination = FormatSet([
            (drmFormatXRGB8888, drmFormatModLinear), (drmFormatXRGB8888, 0x300),
        ])
        #expect(
            try selectScanoutFormat(
                plane: plane, renderTarget: renderTarget, copyDestination: copyDestination)
                == ScanoutFormat(
                    format: drmFormatXRGB8888, modifiers: [drmFormatModLinear],
                    copySourceModifiers: [0x300, 0x200]))
        // Without linear on either side, no layout crosses the devices.
        #expect(throws: ScanoutFormatUnavailable.self) {
            try selectScanoutFormat(
                plane: plane, renderTarget: renderTarget,
                copyDestination: FormatSet([(drmFormatXRGB8888, 0x300)]))
        }
    }

    @Test func scanoutWithoutASharedModifierFailsNamingBothSets() {
        // Both sides take the format only implicitly: the driver's free choice
        // is never allocated.
        var plane = FormatSet()
        plane.add(drmFormatXRGB8888, 0x100)
        plane.add(drmFormatXRGB8888, drmFormatModInvalid)
        var renderTarget = FormatSet()
        renderTarget.add(drmFormatXRGB8888, 0x999)
        renderTarget.add(drmFormatXRGB8888, drmFormatModInvalid)
        #expect(throws: ScanoutFormatUnavailable(plane: plane, renderTarget: renderTarget)) {
            try selectScanoutFormat(plane: plane, renderTarget: renderTarget)
        }
        let failure = ScanoutFormatUnavailable(plane: plane, renderTarget: renderTarget)
        #expect(
            failure.description
                == "no scanout layout is shared: primary plane takes XR24 [0x100 implicit]; "
                + "renderer draws into XR24 [0x999 implicit]")
    }

    @Test func cursorPlaneMustTakeALinearARGBBuffer() {
        var tiledOnly = FormatSet()
        tiledOnly.add(drmFormatARGB8888, 0x0300_0000_0000_0010)
        tiledOnly.add(drmFormatARGB8888, drmFormatModInvalid)
        #expect(!cursorPlaneTakesLinearARGB8888(tiledOnly))
        var linearXRGBOnly = FormatSet()
        linearXRGBOnly.add(drmFormatXRGB8888, drmFormatModLinear)
        #expect(!cursorPlaneTakesLinearARGB8888(linearXRGBOnly))
        var linear = tiledOnly
        linear.add(drmFormatARGB8888, drmFormatModLinear)
        #expect(cursorPlaneTakesLinearARGB8888(linear))
    }

    @Test func inFormatsBlobParse() {
        let blob = Self.synthBlob(
            formats: [drmFormatXRGB8888, drmFormatABGR2101010], modifier: 0x1234)
        let pairs = parseInFormatsBlob(blob)
        #expect(pairs.count == 2)
        #expect(pairs.contains(FormatModifierPair(format: drmFormatXRGB8888, modifier: 0x1234)))
        #expect(pairs.contains(FormatModifierPair(format: drmFormatABGR2101010, modifier: 0x1234)))
        #expect(parseInFormatsBlob(Array(blob.prefix(10))).isEmpty)
    }

    @Test func inFormatsBlobRejectsOversizedTablesAndTruncatedRecords() {
        var oversizedFormats = Self.synthBlob(formats: [drmFormatXRGB8888], modifier: 7)
        Self.replaceU32(.max, at: 8, in: &oversizedFormats)
        #expect(parseInFormatsBlob(oversizedFormats).isEmpty)

        var oversizedModifiers = Self.synthBlob(formats: [drmFormatXRGB8888], modifier: 7)
        Self.replaceU32(.max, at: 16, in: &oversizedModifiers)
        #expect(parseInFormatsBlob(oversizedModifiers).isEmpty)

        let valid = Self.synthBlob(formats: [drmFormatXRGB8888], modifier: 7)
        #expect(parseInFormatsBlob(Array(valid.dropLast())).isEmpty)
    }

    static func replaceU32(_ value: UInt32, at offset: Int, in bytes: inout [UInt8]) {
        for index in 0..<4 {
            bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(index)))
        }
    }
}
