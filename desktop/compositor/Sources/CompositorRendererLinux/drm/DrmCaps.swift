// Swift DRM capability discovery + session ioctls over
// real libdrm.
//
// Init-time capability negotiation an output pipeline needs before scanout:
// enabling the universal-planes + atomic client caps, and reading the cursor
// dimensions / ADDFB2-modifiers / syncobj device caps. DRM-master ownership
// belongs exclusively to libseat; renderer code only uses the descriptor while
// the seat is active.

import CompositorDrmC
import Drm

/// The display file establishes the timing contract once. A new binding
/// resolves the current property IDs and qualifies optional motion afresh.
struct DrmDisplayAdmission: Equatable, Sendable {
    enum Timing: String, Sendable {
        /// The ordinary flip dates the refresh showing this frame.
        case flip
        /// Only the completion is reliable. Neither the timestamp nor the
        /// sequence identifies a refresh, even with vblank notifications.
        case completion
        /// The flip dates an earlier refresh. Only the independent image
        /// observation can date presentation.
        case image
    }

    let driver: String
    let monotonic: Bool
    let timing: Timing

    private init(driver: String, monotonic: Bool, timing: Timing) {
        self.driver = driver
        self.monotonic = monotonic
        self.timing = timing
    }

    func accepts(_ props: AtomicProps) -> Bool {
        timing == .flip || props.crtcTiming.nvidia == timing
    }

    /// Resolve the current CRTC and the device that owns this binding.
    func supportsTimedMotion(fd: Int32, mode: DrmModeInfo, props: AtomicProps) -> Bool {
        guard timing == .image, let image = props.imageTiming else { return false }
        var found: drmDevicePtr?
        guard unsafe drmGetDevice2(fd, 0, &found) == 0, let node = unsafe found else {
            return false
        }
        defer { unsafe drmFreeDevice(&found) }
        guard unsafe node.pointee.bustype == DRM_BUS_PCI,
            let pci = unsafe node.pointee.deviceinfo.pci
        else { return false }
        return unsafe image.qualifiesTimedMotion(
            vendor: pci.pointee.vendor_id, device: pci.pointee.device_id, mode: mode)
    }

    static func admit(
        driver: String?, path: String, monotonic: Bool, crtcs: () -> [[DrmPropertyEntry]]
    ) throws(DisplayBringUpFailure) -> Self {
        guard let driver, !driver.isEmpty else { throw .unidentifiedDriver(device: path) }
        if driver == "nouveau" { throw .unsupportedDisplayDriver(device: path, driver: driver) }
        guard driver == "nvidia-drm" else {
            return Self(driver: driver, monotonic: monotonic, timing: .flip)
        }
        let controllers = crtcs().map(DrmCrtcTiming.init)
        guard let timing = controllers.first?.nvidia,
            controllers.allSatisfy({ $0.nvidia == timing }),
            timing != .image || monotonic
        else { throw .incompatibleNvidiaTiming(device: path) }
        return Self(driver: driver, monotonic: monotonic, timing: timing)
    }

    /// Check the opened scanout node. A render node or an installed package
    /// says nothing about the device that owns this connector.
    static func admit(fd: Int32, path: String, caps: DrmCaps) throws(DisplayBringUpFailure)
        -> Self
    {
        guard let version = unsafe drmGetVersion(fd) else {
            throw .unidentifiedDriver(device: path)
        }
        defer { unsafe drmFreeVersion(version) }
        // libdrm owns the terminated driver name until drmFreeVersion.
        guard let name = unsafe version.pointee.name else {
            throw .unidentifiedDriver(device: path)
        }
        let driver = unsafe String(validatingCString: name)
        return try admit(driver: driver, path: path, monotonic: caps.timestampMonotonic) {
            guard let resources = DrmResources(fd: fd) else { return [] }
            return resources.crtcIds.map {
                DrmProperties.enumerate(fd: fd, objectId: $0, kind: .crtc)
            }
        }
    }
}

/// An unreadable CRTC or a partial extension must never look like a stock
/// controller. Resolve it again on the actual binding after each handoff.
enum DrmCrtcTiming: Equatable, Sendable {
    case standard
    case image(DrmImageTiming)
    case invalid

    init(_ properties: [DrmPropertyEntry]) {
        if properties.contains(where: { $0.name.hasPrefix("NV_BITMEADOW_") }) {
            self = DrmImageTiming(properties).map(Self.image) ?? .invalid
        } else {
            let active = DrmProperties.findId(in: properties, name: "ACTIVE")
            let mode = DrmProperties.findId(in: properties, name: "MODE_ID")
            self = active != 0 && mode != 0 && active != mode ? .standard : .invalid
        }
    }

    var nvidia: DrmDisplayAdmission.Timing? {
        switch self {
        case .standard: .completion
        case .image: .image
        case .invalid: nil
        }
    }
}

/// Resolve the independent image ABI from one CRTC. Use the same checks
/// at device admission, pipeline binding and resume. Never write an ID
/// selected by name alone or retained from another CRTC.
struct DrmImageTiming: Sendable, Equatable {
    let observe: UInt32
    let earliest: UInt32
    /// The driver permits destination-only moves during a timed primary.
    /// Device and mode qualification are separate.
    let advertisesTimedMotion: Bool

    func qualifiesTimedMotion(vendor: UInt16, device: UInt16, mode: DrmModeInfo) -> Bool {
        advertisesTimedMotion && vendor == 0x10de && device == 0x2684
            && mode.isProgressive && mode.vscan <= 1
            && mode.hdisplay == 3840 && mode.vdisplay == 2160 && mode.clock == 1_188_000
            && mode.htotal == 4400 && mode.vtotal == 2250
    }

    init?(_ entries: [DrmPropertyEntry]) {
        func unique(_ name: String) -> DrmPropertyEntry? {
            let matches = entries.filter { $0.name == name }
            guard matches.count == 1, matches[0].id != 0 else { return nil }
            return matches[0]
        }
        guard let clock = unique("NV_BITMEADOW_VBLANK_CLOCK"), clock.immutable, clock.value == 1,
            let abi = unique("NV_BITMEADOW_IMAGE_ABI"), abi.immutable, abi.value == 1,
            let request = unique("NV_BITMEADOW_OBSERVE"), !request.immutable,
            request.value == 0, request.range == 0...1,
            let threshold = unique("NV_BITMEADOW_EARLIEST_PTIMER"), !threshold.immutable,
            threshold.value == 0, threshold.range == 0...UInt64.max,
            Set([clock.id, abi.id, request.id, threshold.id]).count == 4
        else { return nil }
        observe = request.id
        earliest = threshold.id
        if let motion = unique("NV_BITMEADOW_TIMED_CURSOR_ABI") {
            advertisesTimedMotion =
                motion.immutable && motion.value == 1
                && motion.range == 0...1
                && ![clock.id, abi.id, observe, earliest].contains(motion.id)
        } else {
            advertisesTimedMotion = false
        }
    }
}

/// The device + plane capabilities an output reads at init.
struct DrmCaps: Sendable, Equatable {
    var cursorWidth: UInt64
    var cursorHeight: UInt64
    var addFB2Modifiers: Bool
    var syncobj: Bool
    var timestampMonotonic: Bool
}

enum DrmCapabilities {
    // Device caps (drm.h DRM_CAP_*).
    static let capCursorWidth: UInt64 = 0x8
    static let capCursorHeight: UInt64 = 0x9
    static let capAddFB2Modifiers: UInt64 = 0x10
    static let capSyncobj: UInt64 = 0x13
    static let capTimestampMonotonic: UInt64 = 0x6

    // Client caps (drm.h DRM_CLIENT_CAP_*).
    static let clientCapUniversalPlanes: UInt64 = 1
    static let clientCapAtomic: UInt64 = 3
    static let clientCapWritebackConnectors: UInt64 = 5
    static let clientCapPlaneColorPipeline: UInt64 = 7

    /// Read a device capability, or nil if the query failed.
    static func get(fd: Int32, capability: UInt64) -> UInt64? {
        var value: UInt64 = 0
        return unsafe drmGetCap(fd, capability, &value) == 0 ? value : nil
    }

    /// Enable a client capability. Returns true on success.
    @discardableResult
    static func setClientCap(fd: Int32, capability: UInt64, value: UInt64 = 1) -> Bool {
        drmSetClientCap(fd, capability, value) == 0
    }

    /// Enable universal planes then atomic — the order the kernel requires
    /// (atomic implies universal planes). Returns true only if both succeed.
    /// Writeback connectors are enabled too where the device has them, so
    /// outputs can bind them; topology discovery leaves them out. So are
    /// plane color pipelines, on a device whose planes have any: the kernel
    /// then hides every plane's `COLOR_ENCODING` and `COLOR_RANGE`, which
    /// decode YCbCr on a device without them.
    static func enableAtomicModesetting(fd: Int32) -> Bool {
        guard
            setClientCap(fd: fd, capability: clientCapUniversalPlanes)
                && setClientCap(fd: fd, capability: clientCapAtomic)
        else { return false }
        setClientCap(fd: fd, capability: clientCapWritebackConnectors)
        if setClientCap(fd: fd, capability: clientCapPlaneColorPipeline),
            !hasColorPipelines(fd: fd)
        {
            setClientCap(fd: fd, capability: clientCapPlaneColorPipeline, value: 0)
        }
        return true
    }

    private static func hasColorPipelines(fd: Int32) -> Bool {
        guard let planes = DrmPlaneResources(fd: fd) else { return false }
        return planes.planeIds.contains { plane in
            DrmProperties.enumerate(fd: fd, objectId: plane, kind: .plane)
                .contains { $0.name == "COLOR_PIPELINE" }
        }
    }

    /// Read the cursor/modifier/syncobj device caps. Absent caps read as 0/false.
    static func discover(fd: Int32) -> DrmCaps {
        DrmCaps(
            cursorWidth: get(fd: fd, capability: capCursorWidth) ?? 0,
            cursorHeight: get(fd: fd, capability: capCursorHeight) ?? 0,
            addFB2Modifiers: (get(fd: fd, capability: capAddFB2Modifiers) ?? 0) != 0,
            syncobj: (get(fd: fd, capability: capSyncobj) ?? 0) != 0,
            timestampMonotonic: (get(fd: fd, capability: capTimestampMonotonic) ?? 0) != 0)
    }
}
