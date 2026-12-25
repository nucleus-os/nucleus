// Swift noncopyable `drmMode*` result owners + property
// enumeration over real libdrm.
//
// Each KMS describe-the-card result libdrm returns (`drmModeRes`,
// `drmModeConnector`, `drmModeEncoder`, `drmModeCrtc`, `drmModePlane`,
// `drmModePlaneRes`, `drmModeObjectProperties`, `drmModeProperty`,
// `drmModePropertyBlob`) is a heap allocation paired with a `drmModeFree*`.
// These wrappers make that pairing a Swift ownership invariant: one noncopyable
// owner per result, freed exactly once on `deinit`, with the borrowed C arrays
// copied out into value-typed Swift accessors so libdrm memory never escapes
// the owner's lifetime.
//
// On top sits the property enumeration: project an object's properties into
// value-typed entries
// (id + value + name), then resolve a property id/value by name. The name
// matching is pure and value-typed so it is exercised without DRM hardware;
// the libdrm-backed projection runs where a KMS-capable node is open.
import CompositorDrmC

// MARK: - Mode info value

/// A KMS mode, copied out of libdrm's `drmModeModeInfo` so callers never hold a
/// pointer into a `drmModeConnector`'s mode array.
struct DrmModeInfo: Sendable, Equatable {
    var clock: UInt32
    var hdisplay: UInt16
    var htotal: UInt16
    var vdisplay: UInt16
    var vtotal: UInt16
    var vscan: UInt16
    var vrefresh: UInt32
    var flags: UInt32
    var type: UInt32
    var name: String
    /// Exact bytes supplied by libdrm for MODE_ID blob creation. Synthetic policy
    /// fixtures leave this empty because they never create kernel blobs.
    private var kernelBytes: [UInt8]

    /// Whether the mode scans every line every frame: neither interlaced
    /// nor line-doubled, which composition does not produce.
    var isProgressive: Bool {
        flags & (UInt32(DRM_MODE_FLAG_INTERLACE) | UInt32(DRM_MODE_FLAG_DBLSCAN)) == 0
    }

    /// The mode's size and refresh.
    var connectorMode: ConnectorMode {
        ConnectorMode(
            pixelWidth: UInt32(hdisplay), pixelHeight: UInt32(vdisplay),
            refreshMhz: refreshMilliHz)
    }

    /// True for the connector's driver-preferred mode (`DRM_MODE_TYPE_PREFERRED`).
    var isPreferred: Bool { (type & UInt32(DRM_MODE_TYPE_PREFERRED)) != 0 }

    /// Refresh in millihertz, derived from the mode timings rather than the
    /// integer `vrefresh` convenience field. This preserves fractional rates.
    var refreshMilliHz: Int32 {
        guard clock > 0, htotal > 0, vtotal > 0 else {
            return Int32(clamping: UInt64(vrefresh) * 1_000)
        }
        var numerator = UInt64(clock) * 1_000_000
        var denominator = UInt64(htotal) * UInt64(vtotal)
        if (flags & UInt32(DRM_MODE_FLAG_INTERLACE)) != 0 { numerator *= 2 }
        if (flags & UInt32(DRM_MODE_FLAG_DBLSCAN)) != 0 { denominator *= 2 }
        if vscan > 1 { denominator *= UInt64(vscan) }
        let rounded = (numerator + denominator / 2) / denominator
        return Int32(clamping: rounded)
    }

    /// The time from one vblank to the next, in nanoseconds: a progressive
    /// mode's timings at its pixel clock in kilohertz.
    var vblankPeriodNs: UInt64 {
        let milliHz = UInt64(max(refreshMilliHz, 1))
        guard clock > 0, htotal > 0, vtotal > 0, isProgressive, vscan <= 1 else {
            return (1_000_000_000_000 + milliHz / 2) / milliHz
        }
        let pixels = UInt64(htotal) * UInt64(vtotal) * 1_000_000
        return (pixels + UInt64(clock) / 2) / UInt64(clock)
    }

    /// A sequence interrupt during blanking can precede its timestamp
    /// for the first active line. Bound that lead by the whole blank.
    var verticalBlankNs: UInt64 {
        guard isProgressive, vscan <= 1, clock > 0, htotal > 0,
            vdisplay > 0, vtotal > vdisplay
        else { return 0 }
        return UInt64(vtotal - vdisplay) * UInt64(htotal) * 1_000_000 / UInt64(clock)
    }

    init(_ mode: drmModeModeInfo) {
        self.clock = mode.clock
        self.hdisplay = mode.hdisplay
        self.htotal = mode.htotal
        self.vdisplay = mode.vdisplay
        self.vtotal = mode.vtotal
        self.vscan = mode.vscan
        self.vrefresh = mode.vrefresh
        self.flags = mode.flags
        self.type = mode.type
        var raw = mode.name
        self.name = withUnsafeBytes(of: &raw) { bytes in
            unsafe String(cString: bytes.bindMemory(to: CChar.self).baseAddress!)
        }
        var rawMode = mode
        self.kernelBytes = withUnsafeBytes(of: &rawMode) { unsafe Array($0) }
    }

    init(
        clock: UInt32, hdisplay: UInt16, htotal: UInt16,
        vdisplay: UInt16, vtotal: UInt16, vscan: UInt16 = 0,
        vrefresh: UInt32, flags: UInt32 = 0, type: UInt32 = 0, name: String
    ) {
        self.clock = clock
        self.hdisplay = hdisplay
        self.htotal = htotal
        self.vdisplay = vdisplay
        self.vtotal = vtotal
        self.vscan = vscan
        self.vrefresh = vrefresh
        self.flags = flags
        self.type = type
        self.name = name
        self.kernelBytes = []
    }

    static func == (lhs: DrmModeInfo, rhs: DrmModeInfo) -> Bool {
        lhs.clock == rhs.clock
            && lhs.hdisplay == rhs.hdisplay
            && lhs.htotal == rhs.htotal
            && lhs.vdisplay == rhs.vdisplay
            && lhs.vtotal == rhs.vtotal
            && lhs.vscan == rhs.vscan
            && lhs.vrefresh == rhs.vrefresh
            && lhs.flags == rhs.flags
            && lhs.type == rhs.type
            && lhs.name == rhs.name
    }

    /// Create a MODE_ID property blob from the exact kernel mode record captured
    /// during discovery.
    func createModeBlob(fd: Int32) -> UInt32? {
        guard kernelBytes.count == MemoryLayout<drmModeModeInfo>.size else { return nil }
        var blobID: UInt32 = 0
        let result = kernelBytes.withUnsafeBytes {
            unsafe drmModeCreatePropertyBlob(fd, $0.baseAddress, $0.count, &blobID)
        }
        return result == 0 && blobID != 0 ? blobID : nil
    }
}

// MARK: - Resource owners

/// Owns a `drmModeRes` (card resource inventory) and frees it on teardown.
@safe struct DrmResources: ~Copyable {
    private let ptr: drmModeResPtr

    init?(fd: Int32) {
        guard let p = unsafe drmModeGetResources(fd) else { return nil }
        unsafe self.ptr = p
    }

    var connectorIds: [UInt32] {
        unsafe idArray(ptr.pointee.connectors, ptr.pointee.count_connectors)
    }
    var crtcIds: [UInt32] {
        unsafe idArray(ptr.pointee.crtcs, ptr.pointee.count_crtcs)
    }
    var encoderIds: [UInt32] {
        unsafe idArray(ptr.pointee.encoders, ptr.pointee.count_encoders)
    }
    var fbIds: [UInt32] {
        unsafe idArray(ptr.pointee.fbs, ptr.pointee.count_fbs)
    }
    var minWidth: UInt32 { unsafe ptr.pointee.min_width }
    var maxWidth: UInt32 { unsafe ptr.pointee.max_width }
    var minHeight: UInt32 { unsafe ptr.pointee.min_height }
    var maxHeight: UInt32 { unsafe ptr.pointee.max_height }

    deinit { unsafe drmModeFreeResources(ptr) }
}

/// Owns a `drmModeConnector` and frees it on teardown.
@safe struct DrmConnector: ~Copyable {
    private let ptr: drmModeConnectorPtr

    init?(fd: Int32, connectorId: UInt32) {
        guard let p = unsafe drmModeGetConnector(fd, connectorId) else { return nil }
        unsafe self.ptr = p
    }

    var connectorId: UInt32 { unsafe ptr.pointee.connector_id }
    var encoderId: UInt32 { unsafe ptr.pointee.encoder_id }
    var connectorType: UInt32 { unsafe ptr.pointee.connector_type }
    var connectorTypeId: UInt32 { unsafe ptr.pointee.connector_type_id }
    var isConnected: Bool { unsafe ptr.pointee.connection == DRM_MODE_CONNECTED }
    var mmWidth: UInt32 { unsafe ptr.pointee.mmWidth }
    var mmHeight: UInt32 { unsafe ptr.pointee.mmHeight }
    var encoderIds: [UInt32] {
        unsafe idArray(ptr.pointee.encoders, ptr.pointee.count_encoders)
    }

    var modes: [DrmModeInfo] {
        let count = unsafe Int(ptr.pointee.count_modes)
        guard count > 0, let base = unsafe ptr.pointee.modes else { return [] }
        return (0..<count).map { unsafe DrmModeInfo(base[$0]) }
    }

    deinit { unsafe drmModeFreeConnector(ptr) }
}

/// Owns a `drmModeEncoder` and frees it on teardown.
@safe struct DrmEncoder: ~Copyable {
    private let ptr: drmModeEncoderPtr

    init?(fd: Int32, encoderId: UInt32) {
        guard let p = unsafe drmModeGetEncoder(fd, encoderId) else { return nil }
        unsafe self.ptr = p
    }

    var encoderId: UInt32 { unsafe ptr.pointee.encoder_id }
    var crtcId: UInt32 { unsafe ptr.pointee.crtc_id }
    var possibleCrtcs: UInt32 { unsafe ptr.pointee.possible_crtcs }
    var possibleClones: UInt32 { unsafe ptr.pointee.possible_clones }

    deinit { unsafe drmModeFreeEncoder(ptr) }
}

/// Owns a `drmModeCrtc` and frees it on teardown.
@safe struct DrmCrtc: ~Copyable {
    private let ptr: drmModeCrtcPtr

    init?(fd: Int32, crtcId: UInt32) {
        guard let p = unsafe drmModeGetCrtc(fd, crtcId) else { return nil }
        unsafe self.ptr = p
    }

    var crtcId: UInt32 { unsafe ptr.pointee.crtc_id }
    var bufferId: UInt32 { unsafe ptr.pointee.buffer_id }
    var modeValid: Bool { unsafe ptr.pointee.mode_valid != 0 }
    var gammaSize: Int32 { unsafe ptr.pointee.gamma_size }
    var mode: DrmModeInfo { unsafe DrmModeInfo(ptr.pointee.mode) }

    deinit { unsafe drmModeFreeCrtc(ptr) }
}

/// Owns a `drmModePlane` and frees it on teardown.
@safe struct DrmPlane: ~Copyable {
    private let ptr: drmModePlanePtr

    init?(fd: Int32, planeId: UInt32) {
        guard let p = unsafe drmModeGetPlane(fd, planeId) else { return nil }
        unsafe self.ptr = p
    }

    var planeId: UInt32 { unsafe ptr.pointee.plane_id }
    var crtcId: UInt32 { unsafe ptr.pointee.crtc_id }
    var fbId: UInt32 { unsafe ptr.pointee.fb_id }
    var possibleCrtcs: UInt32 { unsafe ptr.pointee.possible_crtcs }
    var formats: [UInt32] {
        unsafe idArray(ptr.pointee.formats, ptr.pointee.count_formats)
    }

    deinit { unsafe drmModeFreePlane(ptr) }
}

/// Owns a `drmModePlaneRes` (plane inventory) and frees it on teardown.
@safe struct DrmPlaneResources: ~Copyable {
    private let ptr: drmModePlaneResPtr

    init?(fd: Int32) {
        guard let p = unsafe drmModeGetPlaneResources(fd) else { return nil }
        unsafe self.ptr = p
    }

    var planeIds: [UInt32] {
        unsafe idArray(ptr.pointee.planes, ptr.pointee.count_planes)
    }

    deinit { unsafe drmModeFreePlaneResources(ptr) }
}

/// Owns a `drmModePropertyBlob` (e.g. a MODE_ID or GAMMA_LUT blob) and frees it
/// on teardown. Copies the blob bytes out on demand.
@safe struct DrmPropertyBlob: ~Copyable {
    private let ptr: drmModePropertyBlobPtr

    init?(fd: Int32, blobId: UInt32) {
        guard let p = unsafe drmModeGetPropertyBlob(fd, blobId) else { return nil }
        unsafe self.ptr = p
    }

    var id: UInt32 { unsafe ptr.pointee.id }
    var length: UInt32 { unsafe ptr.pointee.length }

    var bytes: [UInt8] {
        let len = unsafe Int(ptr.pointee.length)
        guard len > 0, let data = unsafe ptr.pointee.data else { return [] }
        return unsafe Array(UnsafeRawBufferPointer(start: data, count: len))
    }

    deinit { unsafe drmModeFreePropertyBlob(ptr) }
}

// MARK: - Property enumeration

/// One property of a KMS object: its id, current value, and name. Value type,
/// copied out before the libdrm results that produced it are freed.
struct DrmPropertyEntry: Sendable, Equatable {
    var id: UInt32
    var value: UInt64
    var name: String
    var immutable = false
    /// A range property's bounds; nil for any other kind.
    var range: ClosedRange<UInt64>? = nil
    /// An enum property's values and their names; empty for any other kind.
    var enums: [DrmEnumValue] = []

    var enumNames: [String] { enums.map(\.name) }

    /// The value of enum entry `name`, if the property has it.
    func enumValue(named name: String) -> UInt64? {
        enums.first { $0.name == name }?.value
    }
}

/// One entry of an enum property.
struct DrmEnumValue: Sendable, Equatable {
    var name: String
    var value: UInt64
}

/// KMS object kinds the property enumeration runs against.
enum DrmObjectKind: UInt32 {
    case connector = 0xc0c0_c0c0  // DRM_MODE_OBJECT_CONNECTOR
    case crtc = 0xcccc_cccc  // DRM_MODE_OBJECT_CRTC
    case plane = 0xeeee_eeee  // DRM_MODE_OBJECT_PLANE
    case colorop = 0xfafa_fafa  // DRM_MODE_OBJECT_COLOROP
}

enum DrmProperties {
    /// Project an object's properties into value-typed entries: one
    /// `drmModeObjectGetProperties` for the
    /// id/value pairs, then one `drmModeGetProperty` per id for the name.
    /// Returns an empty array when the object has no properties or the query
    /// fails (a fail-soft convention).
    static func enumerate(fd: Int32, objectId: UInt32, kind: DrmObjectKind) -> [DrmPropertyEntry] {
        guard let props = unsafe drmModeObjectGetProperties(fd, objectId, kind.rawValue) else {
            return []
        }
        defer { unsafe drmModeFreeObjectProperties(props) }

        let count = unsafe Int(props.pointee.count_props)
        guard count > 0,
            let ids = unsafe props.pointee.props,
            let values = unsafe props.pointee.prop_values
        else { return [] }

        var entries: [DrmPropertyEntry] = []
        entries.reserveCapacity(count)
        for i in 0..<count {
            let propId = unsafe ids[i]
            guard let prop = unsafe drmModeGetProperty(fd, propId) else { continue }
            defer { unsafe drmModeFreeProperty(prop) }
            var rawName = unsafe prop.pointee.name
            let name = withUnsafeBytes(of: &rawName) { bytes in
                unsafe String(cString: bytes.bindMemory(to: CChar.self).baseAddress!)
            }
            let flags = unsafe prop.pointee.flags
            var range: ClosedRange<UInt64>?
            if flags & UInt32(DRM_MODE_PROP_RANGE) != 0, unsafe prop.pointee.count_values == 2,
                let bounds = unsafe prop.pointee.values, unsafe bounds[0] <= bounds[1]
            {
                range = unsafe bounds[0]...bounds[1]
            }
            var enumValues: [DrmEnumValue] = []
            if flags & UInt32(DRM_MODE_PROP_ENUM) != 0, let enums = unsafe prop.pointee.enums {
                for index in 0..<Int(unsafe prop.pointee.count_enums) {
                    var rawEnumName = unsafe enums[index].name
                    let name = withUnsafeBytes(of: &rawEnumName) { bytes in
                        unsafe String(cString: bytes.bindMemory(to: CChar.self).baseAddress!)
                    }
                    enumValues.append(DrmEnumValue(name: name, value: unsafe enums[index].value))
                }
            }
            entries.append(
                DrmPropertyEntry(
                    id: propId, value: unsafe values[i], name: name,
                    immutable: flags & UInt32(DRM_MODE_PROP_IMMUTABLE) != 0, range: range,
                    enums: enumValues))
        }
        return entries
    }

    /// Resolve a property id by name on a live object (0 when absent), mirroring
    /// `findProperty`.
    static func findId(fd: Int32, objectId: UInt32, kind: DrmObjectKind, name: String) -> UInt32 {
        findId(in: enumerate(fd: fd, objectId: objectId, kind: kind), name: name)
    }

    /// Resolve a property value by name on a live object (nil when absent),
    /// mirroring `getObjectPropertyValue`.
    static func findValue(fd: Int32, objectId: UInt32, kind: DrmObjectKind, name: String) -> UInt64?
    {
        findValue(in: enumerate(fd: fd, objectId: objectId, kind: kind), name: name)
    }

    // Pure matching over already-projected entries — testable without hardware.

    /// First matching property id, or 0 when absent (the "0 = missing"
    /// sentinel atomic-prop discovery keys on).
    static func findId(in entries: [DrmPropertyEntry], name: String) -> UInt32 {
        entries.first(where: { $0.name == name })?.id ?? 0
    }

    /// First matching property value, or nil when absent.
    static func findValue(in entries: [DrmPropertyEntry], name: String) -> UInt64? {
        entries.first(where: { $0.name == name })?.value
    }
}

// MARK: - Shared helpers

/// Copy a libdrm `uint32_t *` + count into a Swift array. The `count` arrives as
/// libdrm's `int`; a negative/zero count yields an empty array.
private func idArray(_ base: UnsafeMutablePointer<UInt32>?, _ count: Int32) -> [UInt32] {
    guard count > 0, let base = unsafe base else { return [] }
    return unsafe Array(UnsafeBufferPointer(start: base, count: Int(count)))
}

private func idArray(_ base: UnsafeMutablePointer<UInt32>?, _ count: UInt32) -> [UInt32] {
    guard count > 0, let base = unsafe base else { return [] }
    return unsafe Array(UnsafeBufferPointer(start: base, count: Int(count)))
}
