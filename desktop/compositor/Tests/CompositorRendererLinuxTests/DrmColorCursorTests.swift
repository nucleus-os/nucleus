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

    private static func image(generation: UInt64, x: Int32 = 4) -> OutputCursor {
        OutputCursor(
            pixels: [1, 2, 3, 255], width: 1, height: 1, x: x, y: 5, generation: generation)
    }

    /// The desktop asks for a frame only where the image must change: a
    /// cursor the plane refused goes into frames, and the next image goes
    /// back to the plane, in a frame that takes the old one out.
    @Test func aRefusedPlaneLeavesTheCursorToFramesUntilTheNextImage() throws {
        var cursor = CursorPresentation(planeSize: .init(width: 64, height: 64))
        let first = Self.image(generation: 1)
        let authorized = cursor.authorize(first, expectedFrameNs: nil)
        let authorization = try #require(authorized)
        #expect(authorization.plan == .plane(first))
        #expect(!cursor.needsFrame)
        #expect(cursor.authorize(first, expectedFrameNs: nil) == nil)
        let moved = Self.image(generation: 1, x: 9)
        #expect(cursor.authorize(moved, expectedFrameNs: 7)?.expectedFrameNs == 7)

        // The plane refuses the image: from now on only frames show it.
        let refused = cursor.refusePlane(1)
        let composed = try #require(refused)
        #expect(composed.plan == .composed(moved))
        #expect(cursor.needsFrame)
        #expect(cursor.refusePlane(1) == nil)
        let plan = cursor.plan(moved)
        cursor.ask(plan)
        #expect(!cursor.needsFrame)
        #expect(cursor.changesImage(plan))
        cursor.settle(plan, accepted: false)
        #expect(cursor.needsFrame)
        cursor.ask(plan)
        cursor.settle(plan, accepted: true)
        #expect(cursor.composed == moved)
        #expect(!cursor.needsFrame)
        // A move is the frames' to show too.
        let further = Self.image(generation: 1, x: 12)
        #expect(cursor.authorize(further, expectedFrameNs: nil)?.plan == .composed(further))
        #expect(cursor.needsFrame)

        // The next image is the plane's, and a frame takes the old one out.
        let second = Self.image(generation: 2, x: 12)
        #expect(cursor.authorize(second, expectedFrameNs: nil)?.plan == .plane(second))
        #expect(cursor.needsFrame)
        #expect(
            CursorComposition(previous: cursor.composed, image: nil).damage == [moved.bounds])
        let recovered = cursor.plan(second)
        cursor.ask(recovered)
        cursor.settle(recovered, accepted: true)
        #expect(cursor.composed == nil)
        #expect(!cursor.needsFrame)
        // Hiding the cursor takes no frame once the plane holds it.
        #expect(cursor.authorize(nil, expectedFrameNs: nil)?.plan == .hidden)
        #expect(!cursor.needsFrame)
    }

    /// The desktop knows the plane's size, so an image it cannot hold is
    /// composed without asking the display.
    @Test(arguments: [nil, CursorPlaneSize(width: 64, height: 32)])
    func aPlaneThatCannotHoldTheImageIsNeverAsked(_ planeSize: CursorPlaneSize?) throws {
        var cursor = CursorPresentation(planeSize: planeSize)
        let image = OutputCursor(
            pixels: Array(repeating: 255, count: 33 * 33 * 4), width: 33, height: 33, x: 0, y: 0,
            generation: 1)
        let authorized = cursor.authorize(image, expectedFrameNs: nil)
        let authorization = try #require(authorized)
        #expect(authorization.plan == .composed(image))
        #expect(cursor.needsFrame)
        cursor.ask(authorization.plan)
        cursor.settle(authorization.plan, accepted: true)
        #expect(!cursor.needsFrame)
        _ = cursor.authorize(nil, expectedFrameNs: nil)
        #expect(cursor.needsFrame)
    }

    /// The plane shows the newest authorized cursor by itself until a frame's
    /// image holds one; a frame carries the newest cursor rather than the one
    /// it was asked with.
    @Test func thePlaneCommitsTheNewestAuthorizedCursor() {
        var plane = PlaneCursor()
        #expect(plane.due == nil)
        let first = Self.image(generation: 1)
        plane.authorize(.init(plan: .plane(first), expectedFrameNs: nil), nowNs: 0, refreshNs: 10)
        #expect(plane.due == .plane(first))
        let moved = Self.image(generation: 1, x: 9)
        plane.authorize(.init(plan: .plane(moved), expectedFrameNs: nil), nowNs: 0, refreshNs: 10)
        // A frame asked with the older cursor shows the newest.
        #expect(plane.plan(for: .plane(first)) == .plane(moved))
        #expect(plane.plan(for: .hidden) == .plane(moved))
        plane.committed(.plane(moved))
        #expect(plane.shown == moved)
        #expect(plane.due == nil)

        // A frame whose image holds the cursor keeps it, and until a frame
        // takes it out the plane commits nothing alone.
        let composed = Self.image(generation: 1, x: 12)
        #expect(plane.plan(for: .composed(composed)) == .composed(composed))
        plane.committed(.composed(composed))
        #expect(plane.imageHoldsCursor && plane.shown == nil)
        plane.authorize(.init(plan: .hidden, expectedFrameNs: nil), nowNs: 0, refreshNs: 10)
        #expect(plane.due == nil)
        #expect(plane.plan(for: .hidden) == .hidden)
        plane.committed(.hidden)
        #expect(!plane.imageHoldsCursor)
        #expect(plane.due == nil)
    }

    /// A refused image never goes back to the plane: frames hold it, and the
    /// plane keeps what it showed.
    @Test func aRefusedImageIsLeftToFrames() {
        var plane = PlaneCursor()
        let first = Self.image(generation: 1)
        plane.authorize(.init(plan: .plane(first), expectedFrameNs: nil), nowNs: 0, refreshNs: 10)
        plane.committed(.plane(first))
        let second = Self.image(generation: 2)
        plane.authorize(.init(plan: .plane(second), expectedFrameNs: nil), nowNs: 0, refreshNs: 10)
        #expect(!plane.refuses(.plane(second)))
        plane.refuse(.plane(second))
        #expect(plane.refuses(.plane(second)))
        #expect(!plane.refuses(.composed(second)))
        #expect(plane.due == nil)
        #expect(plane.plan(for: .plane(second)) == .plane(second))
        #expect(plane.plan(for: .composed(second)) == .composed(second))
        #expect(plane.shown == first)
    }

    @Test func thePlaneCommitsAMarginBeforeTheNextVblankItCanMake() {
        let margin = PlaneCursor.commitMarginNs
        let plane = PlaneCursor()
        func commitNs(_ now: UInt64, lastFlip: UInt64?, variable: Bool = false) -> UInt64 {
            plane.commitNs(
                nowNs: now, lastFlipNs: lastFlip, refreshNs: 16_000_000, variableRefresh: variable)
        }
        #expect(commitNs(5_000_000, lastFlip: nil) == 5_000_000)
        #expect(commitNs(5_000_000, lastFlip: 1_000_000) == 17_000_000 - margin)
        // Past the deadline the next vblank is the earliest.
        #expect(commitNs(16_500_000, lastFlip: 1_000_000) == 33_000_000 - margin)
        #expect(commitNs(100_000_000, lastFlip: 1_000_000) == 113_000_000 - margin)
        // A grid that old has drifted: the plane commits at once.
        let stale = 1_000_000 + PlaneCursor.gridLifetimeNs + 1
        #expect(commitNs(stale, lastFlip: 1_000_000) == stale)
        // At variable refresh the panel takes a flip a refresh after the last,
        // or as soon as a later commit reaches it.
        #expect(commitNs(5_000_000, lastFlip: 1_000_000, variable: true) == 17_000_000 - margin)
        #expect(commitNs(20_000_000, lastFlip: 1_000_000, variable: true) == 20_000_000)
    }

    /// The display wakes at the deadline or a little after it. The vblank it
    /// aims at is the one it could make when the cursor became due, so a late
    /// wake commits at once instead of aiming a refresh further every time.
    @Test func aLateWakeCommitsAtOnce() {
        let margin = PlaneCursor.commitMarginNs
        var plane = PlaneCursor()
        plane.authorize(
            .init(plan: .plane(Self.image(generation: 1)), expectedFrameNs: nil),
            nowNs: 5_000_000, refreshNs: 16_000_000)
        func commitNs(_ now: UInt64, lastFlip: UInt64 = 1_000_000) -> UInt64 {
            plane.commitNs(
                nowNs: now, lastFlipNs: lastFlip, refreshNs: 16_000_000, variableRefresh: false)
        }
        #expect(commitNs(5_000_000) == 17_000_000 - margin)
        #expect(commitNs(16_300_000) == 16_300_000)
        // A later move aims no further while the first is due.
        plane.authorize(
            .init(plan: .plane(Self.image(generation: 1, x: 9)), expectedFrameNs: nil),
            nowNs: 16_400_000, refreshNs: 16_000_000)
        #expect(commitNs(16_500_000) == 16_500_000)
        // After a flip the plane aims at the vblank that follows it.
        #expect(commitNs(17_200_000, lastFlip: 17_000_000) == 33_000_000 - margin)
    }

    /// At variable refresh, or with no vblank to aim at, a move waits for the
    /// frame the desktop expects, at most a refresh after it was authorized.
    /// On a fixed grid it commits at the vblank's deadline.
    @Test func aMoveWaitsForTheExpectedFrameOnlyWhereItWouldCommitAtOnce() {
        let margin = PlaneCursor.commitMarginNs
        let image = Self.image(generation: 1)
        func commitNs(
            expected: UInt64?, variable: Bool, lastFlip: UInt64? = 1_000_000
        ) -> UInt64 {
            var plane = PlaneCursor()
            plane.authorize(
                .init(plan: .plane(image), expectedFrameNs: expected),
                nowNs: 2_000_000, refreshNs: 16_000_000)
            return plane.commitNs(
                nowNs: 2_000_000, lastFlipNs: lastFlip, refreshNs: 16_000_000,
                variableRefresh: variable)
        }
        #expect(commitNs(expected: 17_500_000, variable: true) == 17_500_000)
        #expect(commitNs(expected: 40_000_000, variable: true) == 18_000_000)
        #expect(commitNs(expected: 10_000_000, variable: true) == 17_000_000 - margin)
        #expect(commitNs(expected: 25_000_000, variable: false) == 17_000_000 - margin)
        #expect(commitNs(expected: nil, variable: true) == 17_000_000 - margin)
        #expect(commitNs(expected: 10_000_000, variable: false, lastFlip: nil) == 10_000_000)
        #expect(commitNs(expected: 40_000_000, variable: false, lastFlip: nil) == 18_000_000)
        #expect(commitNs(expected: nil, variable: false, lastFlip: nil) == 2_000_000)
    }

    /// Where the plane would commit at once, a frame asked for with the cursor
    /// carries it instead, unless it takes longer than a refresh or the
    /// display answers it without a commit. Before a vblank the plane aims at
    /// the frame makes its deadline or misses that vblank anyway.
    @Test(arguments: [false, true])
    func aFrameAskedForWithTheCursorHoldsAnImmediateCommit(variable: Bool) {
        let margin = PlaneCursor.commitMarginNs
        let image = Self.image(generation: 1)
        var plane = PlaneCursor()
        let asked: UInt64 = 100_000_000
        let refresh: UInt64 = 16_000_000
        plane.authorize(
            .init(plan: .plane(image), expectedFrameNs: nil, withFrame: true),
            nowNs: asked, refreshNs: refresh)
        func commitNs(_ now: UInt64, lastFlip: UInt64?) -> UInt64 {
            plane.commitNs(
                nowNs: now, lastFlipNs: lastFlip, refreshNs: refresh, variableRefresh: variable)
        }
        // No grid: the plane waits for the frame, a refresh at most.
        #expect(commitNs(asked, lastFlip: nil) == asked + refresh)
        #expect(commitNs(asked + 2 * refresh, lastFlip: nil) == asked + 2 * refresh)
        // A vblank ahead: its deadline, or at variable refresh the frame.
        let recent = asked - 1_000_000
        #expect(
            commitNs(asked, lastFlip: recent)
                == (variable ? asked + refresh : recent + refresh - margin))
        // At variable refresh a flip long ago lets the panel flip at once.
        let longAgo = asked - 50_000_000
        #expect(
            commitNs(asked, lastFlip: longAgo)
                == (variable ? asked + refresh : longAgo + 4 * refresh - margin))
        plane.frameAnswered()
        #expect(commitNs(asked, lastFlip: nil) == asked)
        #expect(
            commitNs(asked, lastFlip: longAgo)
                == (variable ? asked : longAgo + 4 * refresh - margin))
    }

    /// A mode's period comes from its pixel clock, finer than its rounded
    /// rate.
    @Test func aModesPeriodComesFromItsPixelClock() {
        func period(clock: UInt32, refresh: UInt32) -> UInt64 {
            DrmModeInfo(
                clock: clock, hdisplay: 1920, htotal: 2200, vdisplay: 1080, vtotal: 1125,
                vrefresh: refresh, type: 0, name: "1080p"
            ).vblankPeriodNs
        }
        #expect(period(clock: 148_500, refresh: 60) == 16_666_667)
        #expect(period(clock: 148_352, refresh: 59) == 16_683_294)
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
