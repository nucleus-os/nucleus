import CompositorDisplayPlanning
internal import DmaBufLayout
import BitmeadowGraphics
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

// The compositor block-reason gate (ordering, shell-output gating) and the
// per-surface eligibility checks (viewport, geometry, dmabuf, opaque format,
// modifier). Fully hardware-independent.
@Suite struct DrmScanoutTests {
    @Test func scanoutChecksTheRunningDriverOnEveryCrtc() throws {
        let path = "/dev/dri/card-test"
        let clock = DrmPropertyEntry(
            id: 10, value: 1, name: "NV_BITMEADOW_VBLANK_CLOCK", immutable: true)
        var writable = clock
        writable.immutable = false
        var disabled = clock
        disabled.value = 0
        var incompatible = clock
        incompatible.value = 2

        func admit(_ driver: String?, _ crtcs: [[DrmPropertyEntry]], monotonic: Bool = true)
            throws(DisplayBringUpFailure) -> DrmDisplayAdmission
        {
            try DrmDisplayAdmission.admit(driver: driver, path: path, monotonic: monotonic) {
                crtcs
            }
        }

        for driver in [nil, ""] {
            #expect(throws: DisplayBringUpFailure.unidentifiedDriver(device: path)) {
                try admit(driver, [[clock]])
            }
        }
        let failure = DisplayBringUpFailure.incompatibleNvidiaTiming(device: path)
        for crtcs in [[], [[]], [[clock], []], [[writable]], [[disabled]], [[incompatible]]] {
            #expect(throws: failure) { try admit("nvidia-drm", crtcs) }
        }
        let unsupported = DisplayBringUpFailure.unsupportedDisplayDriver(
            device: path, driver: "nouveau")
        #expect(throws: unsupported) {
            try admit("nouveau", [])
        }
        #expect(throws: failure) { try admit("nvidia-drm", [[clock]], monotonic: false) }
        let image = DrmPropertyEntry(
            id: 11, value: 1, name: "NV_BITMEADOW_IMAGE_ABI", immutable: true)
        let observe = DrmPropertyEntry(
            id: 12, value: 0, name: "NV_BITMEADOW_OBSERVE", range: 0...1)
        let earliest = DrmPropertyEntry(
            id: 13, value: 0, name: "NV_BITMEADOW_EARLIEST_PTIMER", range: 0...UInt64.max)
        let complete = [clock, image, observe, earliest]
        for index in complete.indices {
            var missing = complete
            missing.remove(at: index)
            #expect(throws: failure) { try admit("nvidia-drm", [complete, missing]) }
        }
        for broken in [writable, disabled, incompatible] {
            let entries = [broken, image, observe, earliest]
            #expect(throws: failure) { try admit("nvidia-drm", [entries]) }
        }
        let driver = try admit("nvidia-drm", [complete, complete])
        #expect(driver.timing == .image)
        #expect(driver.planeColor == .nvidia)
        #expect(throws: failure) { try admit("nvidia-drm", [complete], monotonic: false) }
        func discover(_ entries: [DrmPropertyEntry]) -> AtomicProps {
            AtomicPropsDiscovery.discover(connector: [], crtc: entries, plane: [])
        }
        let active = DrmPropertyEntry(id: 1, value: 1, name: "ACTIVE")
        let modeID = DrmPropertyEntry(id: 2, value: 0, name: "MODE_ID")
        let standard = [active, modeID]
        let stock = try admit("nvidia-drm", [standard, standard])
        #expect(stock.timing == .completion)
        #expect(stock.planeColor == .bypass)
        #expect(try admit("nvidia-drm", [standard], monotonic: false).timing == .completion)
        #expect(stock.accepts(discover(standard)))
        #expect(!stock.accepts(discover(complete)))
        #expect(!driver.accepts(discover(standard)))
        #expect(discover(standard).imageTiming == nil)
        for bad in [[], [active], [modeID], standard + [clock], standard + [image]] {
            #expect(throws: failure) { try admit("nvidia-drm", [bad]) }
            #expect(!stock.accepts(discover(bad)))
        }
        for mixed in [[standard, complete], [complete, standard], [standard, []]] {
            #expect(throws: failure) { try admit("nvidia-drm", mixed) }
        }
        var replacement = complete
        replacement[2].id = 52
        replacement[3].id = 53
        #expect(try admit("nvidia-drm", [replacement]) == driver)
        let rebound = discover(replacement)
        #expect(driver.accepts(rebound))
        #expect(rebound.imageTiming?.observe == 52)
        #expect(rebound.imageTiming?.earliest == 53)
        let motion = DrmPropertyEntry(
            id: 14, value: 1, name: "NV_BITMEADOW_TIMED_CURSOR_ABI", immutable: true, range: 0...1)
        let qualified = try #require(discover(complete + [motion]).imageTiming)
        let mode = DrmModeInfo(
            clock: 1_188_000, hdisplay: 3840, htotal: 4400,
            vdisplay: 2160, vtotal: 2250, vrefresh: 120, name: "3840x2160")
        #expect(!stock.supportsTimedMotion(fd: -1, mode: mode, props: discover(standard)))
        #expect(throws: failure) { try admit("nvidia-drm", [standard + [motion]]) }
        #expect(qualified.qualifiesTimedMotion(vendor: 0x10de, device: 0x2684, mode: mode))
        #expect(!qualified.qualifiesTimedMotion(vendor: 0x10de, device: 0x2782, mode: mode))
        #expect(!qualified.qualifiesTimedMotion(vendor: 0x1002, device: 0x2684, mode: mode))
        var others = [DrmModeInfo](repeating: mode, count: 7)
        others[0].clock /= 2
        others[1].htotal += 1
        others[2].vtotal += 1
        others[3].hdisplay /= 2
        others[4].vdisplay /= 2
        others[5].vscan = 2
        others[6].flags = 1 << 4  // DRM_MODE_FLAG_INTERLACE
        for other in others {
            #expect(!qualified.qualifiesTimedMotion(vendor: 0x10de, device: 0x2684, mode: other))
        }
        var invalid = [DrmPropertyEntry](repeating: motion, count: 6)
        invalid[0].id = 0
        invalid[1].id = clock.id
        invalid[2].value = 0
        invalid[3].value = 2
        invalid[4].immutable = false
        invalid[5].range = 0...2
        for optional in [[], [motion, motion]] + invalid.map({ [$0] }) {
            let props = discover(replacement + optional)
            #expect(driver.accepts(props))
            #expect(props.imageTiming?.advertisesTimedMotion == false)
            let timing = try #require(props.imageTiming)
            #expect(!timing.qualifiesTimedMotion(vendor: 0x10de, device: 0x2684, mode: mode))
        }
        for index in complete.indices {
            var malformed = complete
            malformed[index].id = 0
            var duplicate = complete
            duplicate[index].id = complete[(index + 1) % complete.count].id
            var wrongKind = complete
            wrongKind[index].immutable.toggle()
            var dirty = complete
            dirty[index].value = 2
            for entries in [malformed, duplicate, wrongKind, dirty, complete + [complete[index]]] {
                #expect(throws: failure) { try admit("nvidia-drm", [entries]) }
                #expect(!driver.accepts(discover(entries)))
            }
        }
        replacement[3].range = 0...UInt64(UInt32.max)
        #expect(!driver.accepts(discover(replacement)))
        for other in ["vkms", "amdgpu", "i915", "xe"] {
            let admitted = try admit(other, [])
            #expect(admitted.timing == .flip)
            #expect(admitted.planeColor == .standard)
            #expect(admitted.accepts(discover([])))
            #expect(admitted != driver)
            #expect(try admit(other, [], monotonic: false) != admitted)
        }
    }

    @Test func clientStorageRequiresAnIdentifiedDisplayDriverWithSafeImport() {
        func takesClientBuffers(_ driver: String?) -> Bool {
            ClientScanoutPolicy(driver: driver, displayMemory: { nil }).takesClientBuffers
        }
        #expect(!takesClientBuffers("nvidia-drm"))
        #expect(!takesClientBuffers(nil))
        #expect(!takesClientBuffers(""))
        #expect(takesClientBuffers("amdgpu"))
        #expect(takesClientBuffers("i915"))
        #expect(takesClientBuffers("vkms"))
    }

    /// NVIDIA's planes convert only with the CRTC's output curve.
    @Test func planeConversionRequiresAQualifiedColorPath() {
        let planes = DrmPlaneColorPipelines(property: 1, bypassValue: 0, pipelines: [])
        var withCurve = planes
        withCurve.hasOutputCurve = true
        #expect(!DrmPlaneColorPolicy.nvidia.converts(on: planes))
        #expect(DrmPlaneColorPolicy.nvidia.converts(on: withCurve))
        #expect(!DrmPlaneColorPolicy.bypass.converts(on: withCurve))
        #expect(DrmPlaneColorPolicy.standard.converts(on: planes))
    }

    /// NVIDIA's planes ignore the properties, so they decode only with the
    /// matrix of a pipeline that converts.
    @Test func videoIsDecodedByWhatTheDriverHonors() throws {
        let properties = try #require(
            DrmDecodingProperties(plane: [
                DrmPropertyEntry(
                    id: 7, value: 0, name: "COLOR_ENCODING",
                    enums: [
                        DrmEnumValue(name: "ITU-R BT.601 YCbCr", value: 0),
                        DrmEnumValue(name: "ITU-R BT.709 YCbCr", value: 1),
                    ]),
                DrmPropertyEntry(
                    id: 8, value: 0, name: "COLOR_RANGE",
                    enums: [
                        DrmEnumValue(name: "YCbCr limited range", value: 0),
                        DrmEnumValue(name: "YCbCr full range", value: 1),
                    ]),
            ]))
        #expect(
            properties.setting(for: YCbCrEncoding(matrix: .bt709, range: .full))
                == .init(encodingProperty: 7, encoding: 1, rangeProperty: 8, range: 1))
        #expect(properties.setting(for: YCbCrEncoding(matrix: .bt2020)) == nil)

        let matrix = DrmColorop(id: 1, kind: .matrix(dataProperty: 2), bypassProperty: 3)
        let lut = DrmColorop(id: 4, kind: .lut(dataProperty: 5, size: 1024), bypassProperty: 6)
        func pipelines(_ colorops: [DrmColorop]) -> DrmPlaneColorPipelines {
            DrmPlaneColorPipelines(
                property: 1, bypassValue: 0,
                pipelines: [
                    DrmColorPipeline(value: 1, name: "NVIDIA Lite", colorops: colorops)
                ], hasOutputCurve: true)
        }
        let nvidia = DrmPlaneColorPolicy.nvidia
        #expect(nvidia.decoding(properties, through: pipelines([matrix, lut])) == .pipeline)
        #expect(nvidia.decoding(properties, through: pipelines([lut, matrix])) == nil)
        #expect(nvidia.decoding(properties, through: nil) == nil)
        let other = DrmPlaneColorPolicy.standard
        #expect(other.decoding(properties, through: nil) == .properties(properties))
        #expect(other.decoding(nil, through: pipelines([matrix, lut])) == nil)
        let bypass = DrmPlaneColorPolicy.bypass
        #expect(bypass.decoding(properties, through: pipelines([matrix])) == nil)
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
        // Video goes to the plane in its own format.
        var video = Self.surface()
        video.dmabuf?.format = DrmFourcc.nv12
        #expect(
            evaluateDirectScanout(
                candidate: Self.candidate(), surface: video,
                primaryPlaneFormats: Self.planeFormats()) == .blocked(.modifierUnsupported),
            "video-needs-plane-support")
        var unknown = argb
        unknown.dmabuf?.format = drmFormatYUYVForTest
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

/// YUYV ('Y','U','Y','V'): a format no client buffer has.
private let drmFormatYUYVForTest: UInt32 = 0x5659_5559
