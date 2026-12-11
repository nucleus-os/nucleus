// DRM color and cursor helpers over libdrm.
//
// Two pieces: the legacy color properties, held at identity, and cursor-plane
// property discovery,
// placement math, and pixel packing. DrmOutput and DrmCursorPlane consume these
// directly in the live atomic presentation path.

import NucleusCompositorDrmC

// MARK: - Legacy color state

/// The CRTC's legacy color properties, which stay identity: every color
/// conversion, gamma-control ramps included, happens once, in the output's
/// final pass, so capture, composition, and scanout agree.
enum LegacyColorState {
    /// Add full-range RGB, the link's deepest `max bpc`, and identity
    /// `DEGAMMA_LUT`, `CTM`, and `GAMMA_LUT` to an atomic request, clearing
    /// whatever another compositor left. The driver lowers the link's depth
    /// itself when the mode's bandwidth needs it. Optional props (id 0) are
    /// skipped.
    static func addIdentity(
        into builder: inout AtomicRequestBuilder,
        connectorId: UInt32,
        planeId: UInt32,
        crtcId: UInt32,
        props: AtomicProps,
        includePlaneState: Bool
    ) {
        func addOptional(_ objectId: UInt32, _ propId: UInt32, _ value: UInt64, _ label: String) {
            guard propId != 0 else { return }
            builder.add(objectId: objectId, propertyId: propId, value: value, label: label)
        }
        addOptional(connectorId, props.connBroadcastRgb, 1, "connector.Broadcast RGB")
        addOptional(
            connectorId, props.connMaxBpc, UInt64(props.linkBitsPerComponent), "connector.max bpc")
        if includePlaneState {
            addOptional(planeId, props.planeColorRange, 1, "plane.COLOR_RANGE")
        }
        addOptional(crtcId, props.crtcGammaLut, 0, "crtc.GAMMA_LUT")
        addOptional(crtcId, props.crtcDegammaLut, 0, "crtc.DEGAMMA_LUT")
        addOptional(crtcId, props.crtcCtm, 0, "crtc.CTM")
    }
}

// MARK: - Cursor plane

/// The cursor plane's KMS property ids. Mirrors `cursor.PlaneProps`.
struct CursorPlaneProps: Sendable, Equatable {
    var fbId: UInt32 = 0
    var crtcId: UInt32 = 0
    var srcX: UInt32 = 0
    var srcY: UInt32 = 0
    var srcW: UInt32 = 0
    var srcH: UInt32 = 0
    var crtcX: UInt32 = 0
    var crtcY: UInt32 = 0
    var crtcW: UInt32 = 0
    var crtcH: UInt32 = 0

    static func discover(fd: Int32, planeId: UInt32) -> CursorPlaneProps {
        let entries = DrmProperties.enumerate(fd: fd, objectId: planeId, kind: .plane)
        func id(_ name: String) -> UInt32 { DrmProperties.findId(in: entries, name: name) }
        return CursorPlaneProps(
            fbId: id("FB_ID"), crtcId: id("CRTC_ID"),
            srcX: id("SRC_X"), srcY: id("SRC_Y"), srcW: id("SRC_W"), srcH: id("SRC_H"),
            crtcX: id("CRTC_X"), crtcY: id("CRTC_Y"), crtcW: id("CRTC_W"), crtcH: id("CRTC_H"))
    }
}

/// An output's logical placement rectangle (compositor coordinates).
struct OutputRect: Sendable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var maxX: Double { x + width }
    var maxY: Double { y + height }
}

/// The computed cursor-plane geometry for an atomic commit.
struct CursorPlacement: Sendable, Equatable {
    var crtcX: Int64
    var crtcY: Int64
    /// 16.16 fixed-point source size.
    var srcW: UInt64
    var srcH: UInt64
    var crtcW: UInt32
    var crtcH: UInt32
}

/// Compute the cursor plane's destination geometry, or nil when the cursor is
/// outside this output. Mirrors `cursor.Plane.addAtomicState`'s position math:
/// clamp to the output rect, scale into device pixels, offset by the hotspot,
/// and present the source size as 16.16 fixed point.
func cursorPlanePlacement(
    rect: OutputRect,
    fractionalScale: Double,
    cursorX: Double,
    cursorY: Double,
    hotspotX: Int32,
    hotspotY: Int32,
    width: UInt32,
    height: UInt32
) -> CursorPlacement? {
    guard cursorX >= rect.x, cursorX < rect.maxX, cursorY >= rect.y, cursorY < rect.maxY else {
        return nil
    }
    let cx = Int64((cursorX - rect.x) * fractionalScale)  // truncates toward zero
    let cy = Int64((cursorY - rect.y) * fractionalScale)
    return CursorPlacement(
        crtcX: cx - Int64(hotspotX),
        crtcY: cy - Int64(hotspotY),
        srcW: UInt64(width) << 16,
        srcH: UInt64(height) << 16,
        crtcW: width,
        crtcH: height)
}

/// Pack a cursor image into a destination buffer of `dstStride × dstHeight`
/// bytes (zero-filled, ARGB8888), clamping the source to the destination. Pure;
/// mirrors `CursorBuffer.upload`'s row copy.
func packCursorPixels(
    source: [UInt8],
    sourceWidth: Int,
    sourceHeight: Int,
    destinationStride: Int,
    destinationWidth: Int,
    destinationHeight: Int
) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: destinationStride * destinationHeight)
    let copyW = min(sourceWidth, destinationWidth)
    let copyH = min(sourceHeight, destinationHeight)
    let sourceStride = sourceWidth * 4
    let rowBytes = copyW * 4
    guard rowBytes > 0 else { return out }
    for y in 0..<copyH {
        let srcOffset = y * sourceStride
        let dstOffset = y * destinationStride
        guard srcOffset + rowBytes <= source.count, dstOffset + rowBytes <= out.count else { break }
        for b in 0..<rowBytes {
            out[dstOffset + b] = source[srcOffset + b]
        }
    }
    return out
}
