internal import NucleusRendering
import NucleusGraphics
import CompositorDrmC
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

// Legacy color properties held at identity, and the cursor-plane placement
// math + pixel packing. Hardware-independent.
@Suite struct DrmColorCursorTests {
    /// The legacy color properties go to identity on every commit, clearing
    /// a ramp another compositor or a gamma tool left on the CRTC.
    @Test func legacyColorPropertiesStayIdentity() {
        var builder = AtomicRequestBuilder()!
        let props = AtomicProps(
            connBroadcastRgb: 50, connMaxBpc: 54, linkBitsPerComponent: 12, crtcGammaLut: 51,
            crtcDegammaLut: 0, crtcCtm: 52, planeColorRange: 53)
        OutputColorSignal.add(
            into: &builder, connectorId: 1, planeId: 2, crtcId: 3,
            props: props, hdrMetadataBlob: 0, includePlaneState: true)
        // Broadcast RGB + max bpc + COLOR_RANGE + GAMMA_LUT + CTM; DEGAMMA_LUT's
        // id 0 is skipped.
        #expect(builder.count == 5)
        #expect(builder.entries.contains { $0.label == "connector.max bpc" && $0.value == 12 })
        #expect(
            builder.entries.contains { $0.label == "crtc.GAMMA_LUT" && $0.value == 0 }
                && builder.entries.contains { $0.label == "crtc.CTM" && $0.value == 0 })
        #expect(
            builder.entries.contains {
                $0.label == "connector.Broadcast RGB" && $0.value == 1
            })
        var withoutPlane = AtomicRequestBuilder()!
        OutputColorSignal.add(
            into: &withoutPlane, connectorId: 1, planeId: 2, crtcId: 3,
            props: props, hdrMetadataBlob: 0, includePlaneState: false)
        #expect(
            withoutPlane.count == 4
                && !withoutPlane.entries.contains { $0.label == "plane.COLOR_RANGE" })
    }

    /// An SDR output signals the default colorimetry without HDR metadata,
    /// clearing what another compositor left; an HDR10 output signals
    /// BT.2020 and its metadata blob.
    @Test func theConnectorSignalsWhatTheFinalPassEncodes() {
        let props = AtomicProps(
            connColorspace: 60, colorspaceDefault: 0, colorspaceBT2020: 9,
            connHdrOutputMetadata: 61)
        func signaled(_ blob: UInt32) -> (colorspace: UInt64?, metadata: UInt64?) {
            var builder = AtomicRequestBuilder()!
            OutputColorSignal.add(
                into: &builder, connectorId: 1, planeId: 2, crtcId: 3,
                props: props, hdrMetadataBlob: blob, includePlaneState: false)
            return (
                builder.entries.first { $0.label == "connector.Colorspace" }?.value,
                builder.entries.first { $0.label == "connector.HDR_OUTPUT_METADATA" }?.value
            )
        }
        let sdr = signaled(0)
        #expect(sdr.colorspace == 0 && sdr.metadata == 0, "\(sdr)")
        let hdr = signaled(77)
        #expect(hdr.colorspace == 9 && hdr.metadata == 77, "\(hdr)")
    }

    /// The HDR10 infoframe carries ST 2084, the display's primaries in
    /// 0.00002 units, and its luminances: peak and frame average in cd/m²,
    /// minimum in 0.0001 cd/m².
    @Test func hdrMetadataDescribesTheDisplay() {
        let bytes = OutputColorSignal.hdrMetadata(
            HDRSignal(
                masteringPrimaries: .displayP3, minimumLuminance: 0.05,
                maximumLuminance: 600, maximumFrameAverageLuminance: 400))
        #expect(bytes.count == MemoryLayout<hdr_output_metadata>.size)
        let metadata = bytes.withUnsafeBytes {
            unsafe $0.loadUnaligned(as: hdr_output_metadata.self)
        }
        let frame = metadata.hdmi_metadata_type1
        #expect(metadata.metadata_type == 0 && frame.eotf == 2 && frame.metadata_type == 0)
        func word(_ index: Int) -> UInt16 {
            UInt16(bytes[6 + 2 * index]) | UInt16(bytes[7 + 2 * index]) << 8
        }
        #expect(
            (0..<8).map(word) == [34_000, 16_000, 13_250, 34_500, 7_500, 3_000, 15_635, 16_450])
        #expect(frame.max_display_mastering_luminance == 600 && frame.max_cll == 600)
        #expect(frame.min_display_mastering_luminance == 500 && frame.max_fall == 400)
    }

    @Test func cursorPlacement() throws {
        let placement = try #require(
            cursorPlanePlacement(
                x: -4, y: 196,
                imageWidth: 20, imageHeight: 32, width: 64, height: 64))
        #expect(placement.crtcX == -4 && placement.crtcY == 196)
        #expect(placement.srcW == 64 << 16 && placement.srcH == 64 << 16)
        #expect(placement.crtcW == 64 && placement.crtcH == 64)
        #expect(
            cursorPlanePlacement(
                x: 0, y: 0, imageWidth: 65, imageHeight: 32,
                width: 64, height: 64) == nil)
    }

    @Test func aRejectedPlaneComposesWithoutOverwritingTheAcceptedImage() {
        var cursor = CursorPresentation(planeSize: .init(width: 64, height: 64))
        var image = OutputCursor(
            pixels: [1, 2, 3, 255], width: 1, height: 1, x: 4, y: 5, generation: 1)
        #expect(cursor.needsPresent(of: image))
        #expect(!cursor.needsPresent(of: nil))
        #expect(cursor.canCommitPlaneAlone(image))
        let refused = cursor.plan(image)
        #expect(refused.isOnPlane)
        cursor.rejectPlane(of: refused)
        #expect(!cursor.canCommitPlaneAlone(image))
        let software = cursor.plan(image)
        #expect(software.composed == image)
        #expect(cursor.composed == nil)
        cursor.accept(software)
        #expect(cursor.composed == image)
        #expect(!cursor.needsPresent(of: image))
        // Only a frame without the cursor in it frees the plane.
        #expect(!cursor.canCommitPlaneAlone(nil))
        let old = image
        image = OutputCursor(
            pixels: [3, 2, 1, 255], width: 1, height: 1, x: 8, y: 9, generation: 2)
        #expect(cursor.needsPresent(of: image))
        #expect(
            CursorComposition(previous: cursor.composed, image: image).damage == [
                old.bounds, image.bounds,
            ])
        let recovered = cursor.plan(image)
        #expect(recovered.isOnPlane)
        #expect(!cursor.canCommitPlaneAlone(image))
        cursor.accept(recovered)
        #expect(cursor.canCommitPlaneAlone(image))
        #expect(cursor.composed == nil)

        // A plane that refuses the image it shows takes a frame to compose
        // it, and has another attempt after the cursor has been away.
        cursor.rejectPlane(of: recovered)
        #expect(cursor.needsPresent(of: image))
        cursor.accept(cursor.plan(nil))
        #expect(cursor.canCommitPlaneAlone(image))
    }

    /// The desktop knows the plane's size, so an image it cannot hold is
    /// composed without asking the display.
    @Test(arguments: [nil, CursorPlaneSize(width: 64, height: 32)])
    func aPlaneThatCannotHoldTheImageIsNeverAsked(_ planeSize: CursorPlaneSize?) {
        var cursor = CursorPresentation(planeSize: planeSize)
        let image = OutputCursor(
            pixels: Array(repeating: 255, count: 33 * 33 * 4), width: 33, height: 33, x: 0, y: 0,
            generation: 1)
        #expect(!cursor.canCommitPlaneAlone(image))
        #expect(cursor.canCommitPlaneAlone(nil) == (planeSize != nil))
        let plan = cursor.plan(image)
        #expect(plan.composed == image)
        cursor.accept(plan)
        #expect(!cursor.needsPresent(of: image))
        #expect(cursor.needsPresent(of: nil))
    }

    @Test func cursorPixelPacking() {
        // 2x2 ARGB source into a 4-wide (stride 16) 2-tall dest: rows copied,
        // remainder zero.
        let src: [UInt8] = [
            1, 2, 3, 4, 5, 6, 7, 8,  // row 0: 2 px
            9, 10, 11, 12, 13, 14, 15, 16,  // row 1: 2 px
        ]
        let packed = packCursorPixels(
            source: src, sourceWidth: 2, sourceHeight: 2,
            destinationStride: 16, destinationWidth: 4, destinationHeight: 2)
        #expect(packed.count == 32, "pack-size")
        #expect(Array(packed[0..<8]) == [1, 2, 3, 4, 5, 6, 7, 8], "pack-row0")
        #expect(Array(packed[8..<16]) == [0, 0, 0, 0, 0, 0, 0, 0], "pack-row0-remainder-zero")
        #expect(Array(packed[16..<24]) == [9, 10, 11, 12, 13, 14, 15, 16], "pack-row1")
        // Larger source than dest clamps to dest dimensions.
        let big = [UInt8](repeating: 0xAB, count: 4 * 4 * 4)  // 4x4 px
        let clamped = packCursorPixels(
            source: big, sourceWidth: 4, sourceHeight: 4,
            destinationStride: 8, destinationWidth: 2, destinationHeight: 2)
        #expect(
            clamped.count == 16 && clamped.allSatisfy { $0 == 0xAB }, "pack-clamp-larger-source")
    }
}
