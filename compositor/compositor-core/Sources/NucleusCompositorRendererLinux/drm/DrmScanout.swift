// Swift direct-scanout policy: the output block-reason gate +
// the per-surface direct-scanout eligibility checks.
//
// Two pieces: the compositor-level block-reason classification consumed by
// fullscreen-VRR eligibility, and the single-surface fullscreen-candidate checks
// (viewport, geometry, dmabuf, opaque-format, modifier). The live Wayland scene
// supplies these value inputs and DRMScanoutPresenter consumes the result before
// substituting an eligible client framebuffer onto the primary plane.

// MARK: - fourcc (2101010 opaque variants; 8-bit ones live in DrmFormats.swift)

private func scanoutFourcc(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> UInt32 {
    UInt32(a) | (UInt32(b) << 8) | (UInt32(c) << 16) | (UInt32(d) << 24)
}

let drmFormatXRGB2101010 = scanoutFourcc(0x58, 0x52, 0x33, 0x30)  // 'X','R','3','0'
let drmFormatXBGR2101010 = scanoutFourcc(0x58, 0x42, 0x33, 0x30)  // 'X','B','3','0'

let drmFormatABGR8888 = scanoutFourcc(0x41, 0x42, 0x32, 0x34)  // 'A','B','2','4'
let drmFormatARGB2101010 = scanoutFourcc(0x41, 0x52, 0x33, 0x30)  // 'A','R','3','0'

/// The alpha-free format with `format`'s memory layout, which a plane scans
/// out ignoring the alpha bits: the format itself when it has none, nil when
/// it has no such twin. A buffer with alpha scans out as its twin only while
/// its surface declares itself wholly opaque.
func opaqueScanoutFormat(_ format: UInt32) -> UInt32? {
    switch format {
    case drmFormatXRGB8888, drmFormatARGB8888: drmFormatXRGB8888
    case drmFormatXBGR8888, drmFormatABGR8888: drmFormatXBGR8888
    case drmFormatXRGB2101010, drmFormatARGB2101010: drmFormatXRGB2101010
    case drmFormatXBGR2101010, drmFormatABGR2101010: drmFormatXBGR2101010
    default: nil
    }
}

// MARK: - Compositor block-reason gate

/// Why an output cannot direct-scanout this frame (compositor-level, distinct
/// from the per-plane `DirectScanoutBlock`). Mirrors `ScanoutBlockReason`.
enum ScanoutBlockReason: Sendable, Equatable {
    case sessionLocked
    case nativeOverlay
    case layerShell
    case toplevelAnimation
    case operationInFlight
    case remoteHost
    /// The output's final pass converts sRGB content: its display's color,
    /// night light, or a gamma ramp.
    case colorConversion

    var name: String {
        switch self {
        case .sessionLocked: return "session locked"
        case .nativeOverlay: return "native overlay"
        case .layerShell: return "layer-shell surface"
        case .toplevelAnimation: return "toplevel animation"
        case .operationInFlight: return "operation in flight"
        case .remoteHost: return "remote host"
        case .colorConversion: return "color conversion"
        }
    }
}

/// The compositor-state inputs the block-reason gate classifies. Value-typed;
/// the composition root feeds these from the live shell/session/runtime state
/// each frame (public: constructed across the module boundary).
package struct ScanoutInputs: Sendable, Equatable {
    package var sessionLocked = false
    package var notificationCount = 0
    package var hotkeyHasContent = false
    package var layerShellActiveOnOutput = false
    package var toplevelAnimationActiveOnOutput = false
    /// Whether the output being classified is the shell output (notifications /
    /// hotkey overlays render only there).
    package var isShellOutput = false

    package init(
        sessionLocked: Bool = false,
        notificationCount: Int = 0,
        hotkeyHasContent: Bool = false,
        layerShellActiveOnOutput: Bool = false,
        toplevelAnimationActiveOnOutput: Bool = false,
        isShellOutput: Bool = false
    ) {
        self.sessionLocked = sessionLocked
        self.notificationCount = notificationCount
        self.hotkeyHasContent = hotkeyHasContent
        self.layerShellActiveOnOutput = layerShellActiveOnOutput
        self.toplevelAnimationActiveOnOutput = toplevelAnimationActiveOnOutput
        self.isShellOutput = isShellOutput
    }
}

/// Classify why `inputs`' output can't direct-scanout, or nil if unblocked.
/// Mirrors `blockReasonForOutput`'s ordering exactly: lock → notifications →
/// hotkey → layer-shell → animation. A capture never blocks: a frame copy of a
/// directly scanned-out frame copies the client buffer it shows.
func scanoutBlockReason(_ inputs: ScanoutInputs) -> ScanoutBlockReason? {
    if inputs.sessionLocked { return .sessionLocked }
    if inputs.notificationCount > 0 { return inputs.isShellOutput ? .nativeOverlay : nil }
    if inputs.hotkeyHasContent { return inputs.isShellOutput ? .nativeOverlay : nil }
    if inputs.layerShellActiveOnOutput { return .layerShell }
    if inputs.toplevelAnimationActiveOnOutput { return .toplevelAnimation }
    return nil
}

/// Whether the output is blocked from direct scanout this frame.
func scanoutBlocked(_ inputs: ScanoutInputs) -> Bool {
    scanoutBlockReason(inputs) != nil
}

// MARK: - Per-surface direct-scanout eligibility

/// The per-plane reason a surface can't direct-scanout. Mirrors
/// `DirectScanoutBlock` (the subset the single-surface evaluation produces).
enum DirectScanoutBlock: Sendable, Equatable {
    case bufferRemapped
    case alphaModifier
    case layoutRectMismatch
    case surfaceOriginMismatch
    case surfaceSizeMismatch
    case missingDmabuf
    case formatNotOpaque
    case modifierUnsupported
}

package struct ScanoutDmabufInfo: Sendable, Equatable {
    package var format: UInt32
    package var modifier: UInt64
    package var width: UInt32
    package var height: UInt32

    package init(format: UInt32, modifier: UInt64, width: UInt32, height: UInt32) {
        self.format = format
        self.modifier = modifier
        self.width = width
        self.height = height
    }
}

/// The root surface's scanout-relevant attributes (the live Wayland surface state
/// feeds these each frame).
package struct ScanoutSurfaceInfo: Sendable, Equatable {
    package var remapsBuffer = false
    /// Whether the surface's opaque region covers it whole, so a buffer with
    /// alpha may scan out ignoring it.
    package var declaredOpaque = false
    package var hasAlphaModifier = false
    package var currentWidth: UInt32 = 0
    package var currentHeight: UInt32 = 0
    package var dmabuf: ScanoutDmabufInfo?

    package init(
        remapsBuffer: Bool = false,
        declaredOpaque: Bool = false,
        hasAlphaModifier: Bool = false,
        currentWidth: UInt32 = 0,
        currentHeight: UInt32 = 0,
        dmabuf: ScanoutDmabufInfo? = nil
    ) {
        self.remapsBuffer = remapsBuffer
        self.declaredOpaque = declaredOpaque
        self.hasAlphaModifier = hasAlphaModifier
        self.currentWidth = currentWidth
        self.currentHeight = currentHeight
        self.dmabuf = dmabuf
    }
}

/// The fullscreen candidate's output + layout geometry. Mirrors
/// `FullscreenCandidate` (minus the scene-tree handles the promotion builder
/// needs).
package struct FullscreenCandidate: Sendable, Equatable {
    package var outputLogicalX: Double
    package var outputLogicalY: Double
    package var outputLogicalWidth: Double
    package var outputLogicalHeight: Double
    package var outputWidth: UInt32
    package var outputHeight: UInt32
    package var layoutX: Double
    package var layoutY: Double
    package var layoutWidth: UInt32
    package var layoutHeight: UInt32
    package var animatedX: Double
    package var animatedY: Double

    package init(
        outputLogicalX: Double, outputLogicalY: Double,
        outputLogicalWidth: Double, outputLogicalHeight: Double,
        outputWidth: UInt32, outputHeight: UInt32,
        layoutX: Double, layoutY: Double,
        layoutWidth: UInt32, layoutHeight: UInt32,
        animatedX: Double, animatedY: Double
    ) {
        self.outputLogicalX = outputLogicalX
        self.outputLogicalY = outputLogicalY
        self.outputLogicalWidth = outputLogicalWidth
        self.outputLogicalHeight = outputLogicalHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.layoutX = layoutX
        self.layoutY = layoutY
        self.layoutWidth = layoutWidth
        self.layoutHeight = layoutHeight
        self.animatedX = animatedX
        self.animatedY = animatedY
    }
}

/// Direct-scanout eligibility outcome. `.eligible` means the root surface passes
/// every single-surface check and can scan out the primary plane; overlay
/// plane promotion is handled by the composited graphics path.
enum DirectScanoutResult: Sendable, Equatable {
    case eligible
    case blocked(DirectScanoutBlock)
}

private func approxEqual(_ a: Double, _ b: Double) -> Bool {
    abs(a - b) <= 0.01
}

/// Evaluate whether the fullscreen candidate's root surface can direct-scanout
/// onto the primary plane. Mirrors `evaluateFullscreenCandidate`'s single-surface
/// checks, in order; a nil surface (inspect failed) blocks on missing dmabuf.
func evaluateDirectScanout(
    candidate: FullscreenCandidate,
    surface: ScanoutSurfaceInfo?,
    primaryPlaneFormats: FormatSet
) -> DirectScanoutResult {
    guard let surface else { return .blocked(.missingDmabuf) }

    if surface.remapsBuffer { return .blocked(.bufferRemapped) }
    if surface.hasAlphaModifier { return .blocked(.alphaModifier) }

    if !candidate.layoutFillsOutput { return .blocked(.layoutRectMismatch) }
    if !candidate.restsAtOutputOrigin { return .blocked(.surfaceOriginMismatch) }

    if surface.currentWidth != candidate.wholePointWidth
        || surface.currentHeight != candidate.wholePointHeight
    {
        return .blocked(.surfaceSizeMismatch)
    }

    guard let attrs = surface.dmabuf else { return .blocked(.missingDmabuf) }

    // At a scale whose logical size is fractional, a client covering the
    // output's whole points renders past its last pixel; the plane's source
    // rectangle is the mode's size, so it crops that overhang.
    if !candidate.bufferWidths.contains(attrs.width)
        || !candidate.bufferHeights.contains(attrs.height)
    {
        return .blocked(.surfaceSizeMismatch)
    }

    guard let scanoutFormat = opaqueScanoutFormat(attrs.format),
        scanoutFormat == attrs.format || surface.declaredOpaque
    else { return .blocked(.formatNotOpaque) }

    if !primaryPlaneFormats.supportsFormatModifier(scanoutFormat, attrs.modifier) {
        return .blocked(.modifierUnsupported)
    }

    return .eligible
}

// MARK: - Per-output candidate (the composition root pushes one of these per frame)

/// Everything the backend needs to decide one output's direct-scanout eligibility:
/// the output-level block-reason inputs, the fullscreen candidate's geometry, the
/// root surface's scanout attributes (nil when there is no single fullscreen root),
/// and that root surface's client surface id (the buffer that would scan out). Public:
/// the composition root builds it from the live window model and hands it down
/// through `DRMScanoutPresenter.setScanoutCandidates`, mirroring the lock-composition
/// push. The backend runs `evaluate` against the output's cached primary-plane
/// formats.
package struct ScanoutCandidate: Sendable, Equatable {
    package var inputs: ScanoutInputs
    package var candidate: FullscreenCandidate
    package var surface: ScanoutSurfaceInfo?
    package var rootClientSurfaceID: UInt64

    package init(
        inputs: ScanoutInputs,
        candidate: FullscreenCandidate,
        surface: ScanoutSurfaceInfo?,
        rootClientSurfaceID: UInt64
    ) {
        self.inputs = inputs
        self.candidate = candidate
        self.surface = surface
        self.rootClientSurfaceID = rootClientSurfaceID
    }
}

/// One output's combined direct-scanout decision: the output-level gate first,
/// then the per-surface check. Internal — the backend logs decision transitions,
/// promotes eligible buffers, and `@testable` tests assert it.
enum ScanoutEligibility: Sendable, Equatable {
    /// The root surface can scan out the primary plane; carries the buffer id
    /// and what the plane's color pipeline converts it with, nil when the
    /// buffer is in the space the output shows as it is.
    case eligible(rootClientSurfaceID: UInt64, planeColor: DrmPlaneColorSolution? = nil)
    /// The output is blocked by compositor state (lock, overlay, …).
    case blockedOutput(ScanoutBlockReason)
    /// The output is unblocked but the root surface can't scan out (geometry,
    /// format, modifier, …).
    case blockedSurface(DirectScanoutBlock)

    var isEligible: Bool {
        if case .eligible = self { return true }
        return false
    }

    /// A short reason string for the per-frame throttled log.
    var reason: String {
        switch self {
        case .eligible: return "eligible"
        case .blockedOutput(let r): return "output:\(r.name)"
        case .blockedSurface(let b): return "surface:\(b)"
        }
    }
}

extension FullscreenCandidate {
    /// The output's logical width in the whole points a fullscreen window
    /// is configured to: rounded up.
    var wholePointWidth: UInt32 { UInt32(max(1, outputLogicalWidth.rounded(.up))) }
    var wholePointHeight: UInt32 { UInt32(max(1, outputLogicalHeight.rounded(.up))) }

    /// The buffer widths a fullscreen client renders at the output's scale:
    /// the mode's width, up to its whole-point width at that scale.
    var bufferWidths: ClosedRange<UInt32> {
        Self.bufferExtents(outputWidth, logical: outputLogicalWidth, whole: wholePointWidth)
    }
    var bufferHeights: ClosedRange<UInt32> {
        Self.bufferExtents(outputHeight, logical: outputLogicalHeight, whole: wholePointHeight)
    }

    private static func bufferExtents(
        _ pixels: UInt32, logical: Double, whole: UInt32
    ) -> ClosedRange<UInt32> {
        guard logical > 0 else { return pixels...pixels }
        let scale = Double(pixels) / logical
        return pixels...max(pixels, UInt32((Double(whole) * scale).rounded()))
    }

    /// Whether the window's laid-out frame is the output's.
    var layoutFillsOutput: Bool {
        approxEqual(layoutX, outputLogicalX)
            && approxEqual(layoutY, outputLogicalY)
            && layoutWidth == wholePointWidth
            && layoutHeight == wholePointHeight
    }

    /// Whether the window is drawn where it is laid out, not mid-motion.
    var restsAtOutputOrigin: Bool {
        approxEqual(animatedX, outputLogicalX) && approxEqual(animatedY, outputLogicalY)
    }
}

extension ScanoutCandidate {
    /// Whether one client's window fills the output at rest with nothing
    /// composed over it: what variable refresh follows, whether its buffer
    /// scans out directly or through the output's final pass.
    var clientFillsOutput: Bool {
        scanoutBlockReason(inputs) == nil && candidate.layoutFillsOutput
            && candidate.restsAtOutputOrigin
    }

    /// Run the output gate then the per-surface eligibility check against the
    /// output's primary-plane format set.
    func evaluate(primaryPlaneFormats: FormatSet) -> ScanoutEligibility {
        if let blocked = scanoutBlockReason(inputs) { return .blockedOutput(blocked) }
        switch evaluateDirectScanout(
            candidate: candidate, surface: surface, primaryPlaneFormats: primaryPlaneFormats)
        {
        case .eligible: return .eligible(rootClientSurfaceID: rootClientSurfaceID)
        case .blocked(let block): return .blockedSurface(block)
        }
    }
}
