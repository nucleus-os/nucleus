import CompositorDisplayPlanning
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

// The compositor block-reason gate (ordering, shell-output gating) and the
// per-surface eligibility checks (viewport, geometry, dmabuf, opaque format,
// modifier). Fully hardware-independent.
@Suite struct DrmScanoutTests {
    @Test func clientStorageRequiresAnIdentifiedDisplayDriverWithSafeImport() {
        #expect(!DisplayDriverPolicy(driver: "nvidia-drm").storage.takesClientBuffers)
        #expect(!DisplayDriverPolicy(driver: nil).storage.takesClientBuffers)
        #expect(!DisplayDriverPolicy(driver: "").storage.takesClientBuffers)
        #expect(DisplayDriverPolicy(driver: "amdgpu").storage.takesClientBuffers)
        #expect(DisplayDriverPolicy(driver: "i915").storage.takesClientBuffers)
        #expect(DisplayDriverPolicy(driver: "vkms").storage.takesClientBuffers)
    }

    /// NVIDIA's planes convert only with the CRTC's output curve.
    @Test func planeConversionRequiresAnIdentifiedDriverThatConvertsCorrectly() {
        let planes = DrmPlaneColorPipelines(property: 1, bypassValue: 0, pipelines: [])
        var withCurve = planes
        withCurve.hasOutputCurve = true
        #expect(!DisplayDriverPolicy(driver: "nvidia-drm").converts(on: planes))
        #expect(DisplayDriverPolicy(driver: "nvidia-drm").converts(on: withCurve))
        #expect(!DisplayDriverPolicy(driver: nil).converts(on: planes))
        #expect(DisplayDriverPolicy(driver: "vkms").converts(on: planes))
    }

    static func candidate() -> FullscreenCandidate {
        // A 1920×1080 output at (0,0), scale 1, layout filling it exactly.
        FullscreenCandidate(
            outputLogicalX: 0, outputLogicalY: 0, outputLogicalWidth: 1920,
            outputLogicalHeight: 1080,
            outputWidth: 1920, outputHeight: 1080,
            layoutX: 0, layoutY: 0, layoutWidth: 1920, layoutHeight: 1080,
            animatedX: 0, animatedY: 0)
    }

    static func surface() -> ScanoutSurfaceInfo {
        ScanoutSurfaceInfo(
            remapsBuffer: false, currentWidth: 1920, currentHeight: 1080,
            dmabuf: ScanoutDmabufInfo(
                format: drmFormatXRGB8888, modifier: 0x100, width: 1920, height: 1080))
    }

    static func planeFormats() -> FormatSet {
        var s = FormatSet()
        s.add(drmFormatXRGB8888, 0x100)
        return s
    }

    @Test func blockReasonGate() {
        #expect(scanoutBlockReason(OutputScanoutFacts()) == nil, "gate-unblocked")
        // Ordering: lock wins over everything.
        var locked = OutputScanoutFacts()
        locked.sessionLocked = true
        locked.layerShellActiveOnOutput = true
        #expect(scanoutBlockReason(locked) == .sessionLocked, "gate-lock-first")
        // Notifications only block the shell output.
        var notif = OutputScanoutFacts()
        notif.notificationCount = 1
        #expect(scanoutBlockReason(notif) == nil, "gate-notif-non-shell")
        notif.isShellOutput = true
        #expect(scanoutBlockReason(notif) == .nativeOverlay, "gate-notif-shell")
        // Hotkey content, shell output → native overlay.
        var hotkey = OutputScanoutFacts()
        hotkey.hotkeyHasContent = true
        hotkey.isShellOutput = true
        #expect(scanoutBlockReason(hotkey) == .nativeOverlay, "gate-hotkey-shell")
        // Layer-shell and animation block any output.
        var layer = OutputScanoutFacts()
        layer.layerShellActiveOnOutput = true
        #expect(scanoutBlockReason(layer) == .layerShell, "gate-layer-shell")
        var anim = OutputScanoutFacts()
        anim.toplevelAnimationActiveOnOutput = true
        #expect(
            scanoutBlockReason(anim) == .toplevelAnimation, "gate-animation"
        )
    }

    @Test func perSurfaceEligibility() {
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: Self.surface(),
                primaryPlaneFormats: Self.planeFormats()) == .eligible, "eligible")

        // nil surface → missing dmabuf.
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: nil,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.missingDmabuf),
            "block-nil-surface")

        // A cropped or transformed buffer blocks.
        var vp = Self.surface()
        vp.remapsBuffer = true
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: vp,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.bufferRemapped),
            "block-remapped-buffer")

        // An alpha multiplier requires composition.
        var alpha = Self.surface()
        alpha.hasAlphaModifier = true
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: alpha,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.alphaModifier),
            "block-alpha")

        // Layout not filling the output (logical mismatch).
        var layoutMismatch = Self.candidate()
        layoutMismatch.layoutWidth = 1280
        #expect(
            evaluateDirectScanout(
                candidate: layoutMismatch, surface: Self.surface(),
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.layoutRectMismatch),
            "block-layout")

        // Animated origin offset → origin mismatch.
        var animated = Self.candidate()
        animated.animatedX = 5
        #expect(
            evaluateDirectScanout(
                candidate: animated, surface: Self.surface(),
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.surfaceOriginMismatch),
            "block-origin")

        // Surface logical size mismatch.
        var smallSurface = Self.surface()
        smallSurface.currentWidth = 1280
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: smallSurface,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.surfaceSizeMismatch),
            "block-surface-size")

        // dmabuf pixel size mismatch (logical ok, buffer wrong).
        var bufMismatch = Self.surface()
        bufMismatch.dmabuf = ScanoutDmabufInfo(
            format: drmFormatXRGB8888, modifier: 0x100, width: 1280, height: 1080)
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: bufMismatch,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.surfaceSizeMismatch),
            "block-dmabuf-size")

        // A buffer with alpha blocks unless its surface declares itself
        // wholly opaque; then it scans out as its alpha-free twin, which the
        // plane must accept.
        var argb = Self.surface()
        argb.dmabuf = ScanoutDmabufInfo(
            format: drmFormatARGB8888, modifier: 0x100, width: 1920, height: 1080)
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: argb,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.formatNotOpaque),
            "block-not-opaque")
        argb.declaredOpaque = true
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: argb,
                primaryPlaneFormats: Self.planeFormats()) == .eligible,
            "opaque-argb-scans-out")
        var abgr10 = argb
        abgr10.dmabuf?.format = drmFormatABGR2101010
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: abgr10,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.modifierUnsupported),
            "opaque-twin-needs-plane-support")
        var unknown = argb
        unknown.dmabuf?.format = drmFormatNV12ForTest
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: unknown,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.formatNotOpaque),
            "no-alpha-free-twin")

        // Modifier unsupported by the primary plane.
        var unsupported = Self.surface()
        unsupported.dmabuf = ScanoutDmabufInfo(
            format: drmFormatXRGB8888, modifier: 0x999, width: 1920, height: 1080)
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: unsupported,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.modifierUnsupported),
            "block-modifier")
    }
}

/// NV12 ('N','V','1','2'): a format with no alpha-free RGB twin.
private let drmFormatNV12ForTest: UInt32 = 0x3231_564E
