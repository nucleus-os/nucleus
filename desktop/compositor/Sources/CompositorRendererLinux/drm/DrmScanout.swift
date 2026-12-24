internal import CompositorDisplayPlanning
internal import DmaBufLayout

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
    case DrmFourcc.nv12, DrmFourcc.p010: format
    default: nil
    }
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
    /// Nothing tells whether the display can read a client's memory.
    case unverifiedStorage
    /// The display cannot read this buffer's memory.
    case unreadableStorage
}

/// Direct-scanout eligibility outcome. `.eligible` means the root surface passes
/// every single-surface check and can scan out the primary plane; overlay
/// plane promotion is handled by the composited graphics path.
enum DirectScanoutResult: Sendable, Equatable {
    case eligible
    case blocked(DirectScanoutBlock)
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

extension ScanoutCandidate {
    /// Run the output gate then the per-surface eligibility check against the
    /// output's primary-plane format set. `storage` is what keeps the
    /// buffer's memory off the display, if anything does.
    func evaluate(primaryPlaneFormats: FormatSet, storage: DirectScanoutBlock? = nil)
        -> ScanoutEligibility
    {
        if let blocked { return .blockedOutput(blocked) }
        if let storage { return .blockedSurface(storage) }
        switch evaluateDirectScanout(
            candidate: candidate, surface: surface, primaryPlaneFormats: primaryPlaneFormats)
        {
        case .eligible: return .eligible(rootClientSurfaceID: rootClientSurfaceID)
        case .blocked(let block): return .blockedSurface(block)
        }
    }
}
