// DRM color and cursor helpers over libdrm.
//
// Two pieces: the legacy color properties, held at identity, and cursor-plane
// property discovery,
// placement math, and pixel packing. DrmOutput and DrmCursorPlane consume these
// directly in the live atomic presentation path.

import NucleusCompositorDrmC
internal import NucleusRenderer

// MARK: - Legacy color state

/// The output's color signaling. The CRTC's legacy color properties stay
/// identity: every color conversion, gamma-control ramps included, happens
/// once, in the output's final pass, so capture, composition, and scanout
/// agree. The connector signals what the final pass encodes: the default
/// colorimetry in SDR, BT.2020 with PQ metadata in HDR10.
enum OutputColorSignal {
    /// Add full-range RGB, the link's deepest `max bpc`, identity
    /// `DEGAMMA_LUT`, `CTM`, and `GAMMA_LUT`, and the connector's colorimetry
    /// to an atomic request, clearing whatever another compositor left:
    /// `hdrMetadataBlob` is the output's `HDR_OUTPUT_METADATA` in HDR10, and
    /// 0 in SDR. The driver lowers the link's depth itself when the mode's
    /// bandwidth needs it. Optional props (id 0) are skipped.
    static func add(
        into builder: inout AtomicRequestBuilder,
        connectorId: UInt32,
        planeId: UInt32,
        crtcId: UInt32,
        props: AtomicProps,
        hdrMetadataBlob: UInt32,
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
        let colorspace =
            hdrMetadataBlob != 0
            ? props.colorspaceBT2020 ?? props.colorspaceDefault : props.colorspaceDefault
        addOptional(connectorId, props.connColorspace, colorspace, "connector.Colorspace")
        addOptional(
            connectorId, props.connHdrOutputMetadata, UInt64(hdrMetadataBlob),
            "connector.HDR_OUTPUT_METADATA")
    }

    /// The HDR10 static metadata infoframe for `signal`, laid out as the
    /// kernel's `struct hdr_output_metadata`: SMPTE ST 2084, the display's
    /// primaries in units of 0.00002, its peak and frame-average luminance in
    /// cd/m², and its minimum in units of 0.0001 cd/m².
    static func hdrMetadata(_ signal: HDRSignal) -> [UInt8] {
        func chromaticity(_ value: Double) -> UInt16 {
            UInt16(clamping: Int((value * 50_000).rounded()))
        }
        func nits(_ value: Double) -> UInt16 { UInt16(clamping: Int(value.rounded())) }
        let primaries = signal.masteringPrimaries
        let words: [UInt16] = [
            chromaticity(primaries.red.x), chromaticity(primaries.red.y),
            chromaticity(primaries.green.x), chromaticity(primaries.green.y),
            chromaticity(primaries.blue.x), chromaticity(primaries.blue.y),
            chromaticity(primaries.white.x), chromaticity(primaries.white.y),
            nits(signal.maximumLuminance),
            UInt16(clamping: Int((signal.minimumLuminance * 10_000).rounded())),
            nits(signal.maximumLuminance), nits(signal.maximumFrameAverageLuminance),
        ]
        // metadata_type (u32) HDMI_STATIC_METADATA_TYPE1, then the infoframe:
        // eotf HDMI_EOTF_SMPTE_ST2084, its metadata_type, and the u16 fields.
        var bytes: [UInt8] = [0, 0, 0, 0, 2, 0]
        for word in words { bytes += [UInt8(word & 0xFF), UInt8(word >> 8)] }
        bytes += [UInt8](repeating: 0, count: MemoryLayout<hdr_output_metadata>.size - bytes.count)
        return bytes
    }

    /// Create the `HDR_OUTPUT_METADATA` blob for `signal` on `fd`; 0 when the
    /// kernel refuses it.
    static func createHDRMetadataBlob(fd: Int32, _ signal: HDRSignal) -> UInt32 {
        let metadata = hdrMetadata(signal)
        var blob: UInt32 = 0
        let result = metadata.withUnsafeBytes { bytes in
            unsafe drmModeCreatePropertyBlob(fd, bytes.baseAddress, bytes.count, &blob)
        }
        return result == 0 ? blob : 0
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
