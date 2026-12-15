import NucleusCompositorDisplayPlanning
import Testing

@testable import NucleusCompositorRendererLinux
@testable import NucleusRenderer

/// A fullscreen client on an output whose logical size is fractional covers
/// the output's whole points and renders past its last pixel; it still scans
/// out, the plane cropping the overhang.
@Suite struct FractionalScaleScanoutTests {
    /// 2560×1440 at 1.5: 1706.67×960 points, so the window is 1707×960.
    private static let candidate = FullscreenCandidate(
        outputLogicalX: 0, outputLogicalY: 0, outputLogicalWidth: 2560 / 1.5,
        outputLogicalHeight: 960,
        outputWidth: 2560, outputHeight: 1440,
        layoutX: 0, layoutY: 0, layoutWidth: 1707, layoutHeight: 960,
        animatedX: 0, animatedY: 0)

    private static func surface(bufferWidth: UInt32) -> ScanoutSurfaceInfo {
        ScanoutSurfaceInfo(
            remapsBuffer: false, currentWidth: 1707, currentHeight: 960,
            dmabuf: ScanoutDmabufInfo(
                format: drmFormatXRGB8888, modifier: 0x100, width: bufferWidth, height: 1440))
    }

    private static var planeFormats: FormatSet {
        var formats = FormatSet()
        formats.add(drmFormatXRGB8888, 0x100)
        return formats
    }

    @Test func aBufferAtTheWholePointSizeScansOut() {
        // round(1707 × 1.5) = 2561 pixels, one past the mode.
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate, surface: Self.surface(bufferWidth: 2561),
                primaryPlaneFormats: Self.planeFormats) == .eligible)
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate, surface: Self.surface(bufferWidth: 2560),
                primaryPlaneFormats: Self.planeFormats) == .eligible)
    }

    @Test func aBufferLargerThanTheOverhangDoesNot() {
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate, surface: Self.surface(bufferWidth: 2562),
                primaryPlaneFormats: Self.planeFormats) == .blocked(.surfaceSizeMismatch))
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate, surface: Self.surface(bufferWidth: 2559),
                primaryPlaneFormats: Self.planeFormats) == .blocked(.surfaceSizeMismatch))
    }

    @Test func aLayoutShortOfTheWholePointsDoesNotFill() {
        var short = Self.candidate
        short.layoutWidth = 1706
        #expect(!short.layoutFillsOutput)
        #expect(Self.candidate.layoutFillsOutput)
    }
}
