//
// The display topology of a session's seat, from the devices libdrm lists,
// the seat udev assigns each, and the connectors of the seat's own devices.
// Nothing is opened but the seat's primary nodes, briefly, to read their
// connectors: a GPU that drives no display is listed without being used,
// and another seat's devices are never touched.

import Glibc
import CompositorDrmC
import NucleusDiagnostics
import Drm

enum DrmDeviceEnumerator {
    /// Every DRM device libdrm lists with a primary or a render node. The
    /// connectors of `seat`'s devices are read.
    static func enumerate(seat: String) -> Result<[DrmDeviceCandidate], DisplayTopologyError> {
        guard let udev = unsafe udev_new() else { return .failure(.enumerationFailed) }
        defer { unsafe udev_unref(udev) }
        var devices = unsafe [drmDevicePtr?](repeating: nil, count: 32)
        let count = devices.withUnsafeMutableBufferPointer { buf in
            unsafe drmGetDevices2(0, buf.baseAddress, Int32(buf.count))
        }
        guard count >= 0 else { return .failure(.enumerationFailed) }
        // `drmGetDevices2` fills at most `buf.count` entries but returns the total
        // device count, which can exceed the buffer on a host with >32 DRM devices.
        // Clamp to the buffer capacity so neither the loop nor `drmFreeDevices`
        // reads past the 32-element array.
        let filled = unsafe min(Int(count), devices.count)
        defer {
            devices.withUnsafeMutableBufferPointer { buf in
                unsafe drmFreeDevices(buf.baseAddress, Int32(filled))
            }
        }

        var candidates: [DrmDeviceCandidate] = []
        for index in 0..<filled {
            guard let device = unsafe devices[index] else { continue }
            let d = unsafe device.pointee
            let primary = unsafe node(of: d, DRM_NODE_PRIMARY)
            let render = unsafe node(of: d, DRM_NODE_RENDER)
            guard primary != nil || render != nil else { continue }
            var candidate = DrmDeviceCandidate(primaryPath: primary, renderPath: render)
            if unsafe d.bustype == DRM_BUS_PCI, let bus = unsafe d.businfo.pci {
                let address = unsafe pciAddress(bus.pointee)
                candidate.pciAddress = address
                candidate.isBootVGA = isBootVGA(address)
            }
            if let primary {
                candidate.seat = unsafe Self.seat(ofNode: primary, udev: udev)
                if candidate.seat == seat {
                    candidate.connectedDisplays = connectedDisplays(primaryPath: primary)
                }
            }
            candidates.append(candidate)
        }
        return .success(candidates)
    }

    /// The device whose primary node is `primaryPath`, without opening it or
    /// reading its connectors; nil when libdrm lists none.
    static func candidate(primaryPath: String) -> DrmDeviceCandidate? {
        var devices = unsafe [drmDevicePtr?](repeating: nil, count: 32)
        let count = devices.withUnsafeMutableBufferPointer { buf in
            unsafe drmGetDevices2(0, buf.baseAddress, Int32(buf.count))
        }
        guard count >= 0 else { return nil }
        let filled = unsafe min(Int(count), devices.count)
        defer {
            devices.withUnsafeMutableBufferPointer { buf in
                unsafe drmFreeDevices(buf.baseAddress, Int32(filled))
            }
        }
        for index in 0..<filled {
            guard let device = unsafe devices[index] else { continue }
            let d = unsafe device.pointee
            guard unsafe node(of: d, DRM_NODE_PRIMARY) == primaryPath else { continue }
            return DrmDeviceCandidate(
                primaryPath: primaryPath, renderPath: unsafe node(of: d, DRM_NODE_RENDER))
        }
        return nil
    }

    private static func node(of device: drmDevice, _ type: Int32) -> String? {
        guard unsafe (device.available_nodes & (1 << type)) != 0,
            let path = unsafe device.nodes[Int(type)]
        else { return nil }
        return unsafe String(cString: path)
    }

    private static func pciAddress(_ bus: drmPciBusInfo) -> String {
        func hex(_ value: some BinaryInteger, _ width: Int) -> String {
            let raw = String(value, radix: 16)
            return String(repeating: "0", count: max(0, width - raw.count)) + raw
        }
        return "\(hex(bus.domain, 4)):\(hex(bus.bus, 2)):\(hex(bus.dev, 2)).\(hex(bus.func, 1))"
    }

    /// The seat udev assigned the device of `path`: its `ID_SEAT`, or
    /// `seat0` when it names none. Nil before udev has processed the device,
    /// whose seat its rules may yet change.
    private static func seat(ofNode path: String, udev: OpaquePointer) -> String? {
        var status = stat()
        guard unsafe stat(path, &status) == 0,
            let device = unsafe udev_device_new_from_devnum(
                udev, CChar(UInt8(ascii: "c")), status.st_rdev)
        else { return nil }
        defer { unsafe udev_device_unref(device) }
        guard unsafe udev_device_get_is_initialized(device) == 1 else { return nil }
        guard let seat = unsafe udev_device_get_property_value(device, "ID_SEAT") else {
            return "seat0"
        }
        return unsafe String(cString: seat)
    }

    /// The names of the connectors with a display that offers a mode, or nil
    /// when the primary node cannot be read.
    private static func connectedDisplays(primaryPath: String) -> [String]? {
        guard let device = DrmDeviceLifetime(openingNode: primaryPath) else { return nil }
        let fd = device.fileDescriptor
        guard let resources = unsafe drmModeGetResources(fd) else { return nil }
        defer { unsafe drmModeFreeResources(resources) }
        var names: [String] = []
        let connectorCount = unsafe Int(resources.pointee.count_connectors)
        for index in 0..<connectorCount {
            let connectorID = unsafe resources.pointee.connectors[index]
            guard let connector = unsafe drmModeGetConnector(fd, connectorID) else { continue }
            defer { unsafe drmModeFreeConnector(connector) }
            if unsafe connector.pointee.connection == DRM_MODE_CONNECTED,
                unsafe connector.pointee.count_modes > 0
            {
                unsafe names.append(
                    DrmConnectorDescription.connectorName(
                        type: connector.pointee.connector_type,
                        typeIndex: connector.pointee.connector_type_id))
            }
        }
        return names
    }

    private static func isBootVGA(_ pciAddress: String) -> Bool {
        let path = "/sys/bus/pci/devices/\(pciAddress)/boot_vga"
        let descriptor = path.withCString { unsafe open($0, O_RDONLY | O_CLOEXEC) }
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var value: UInt8 = 0
        return unsafe read(descriptor, &value, 1) == 1 && value == 0x31
    }
}

private let discoveryLog = NucleusLogger(subsystem: "drm-discover")

/// Discover the display topology of `seat` for compositor bring-up:
/// enumerate the DRM devices and resolve the named display devices and
/// render node against them (see `resolveDisplayTopology`). Paths compare
/// canonically, so a `/dev/dri/by-path` link names its node. Logs every
/// device of the session, the devices each GPU it renders on drives, and the
/// devices it leaves idle.
package func discoverDisplayTopology(
    seat: String, displays: [String], render: String?
) -> Result<DisplayTopology, DisplayTopologyError> {
    let candidates: [DrmDeviceCandidate]
    switch DrmDeviceEnumerator.enumerate(seat: seat) {
    case .success(let found): candidates = found
    case .failure(let error): return .failure(error)
    }
    let result = resolveDisplayTopology(
        from: candidates, seat: seat, displays: displays.map(canonicalNodePath),
        render: render.map(canonicalNodePath))
    switch result {
    case .success(let topology):
        for device in topology.devices {
            let displays = device.displays.map { "[\($0.joined(separator: ", "))]" } ?? "unreadable"
            let gpu =
                device.hasOwnGPU
                ? "gpu=\(device.renderPath) pci=\(device.pciAddress ?? "none") "
                    + "boot_vga=\(device.isBootVGA)"
                : "gpu=none copied_from=\(device.renderPath)"
            discoveryLog.info("display device \(device.primaryPath) \(gpu) displays=\(displays)")
        }
        let gpus = topology.gpus
        for gpu in gpus {
            let driven = gpu.devices.map(\.primaryPath).joined(separator: ", ")
            discoveryLog.info("driving \(driven) rendered by \(gpu.renderPath)")
        }
        let rendering = Set(gpus.map(\.renderPath))
        for device in topology.devices where !rendering.contains(device.renderPath) {
            discoveryLog.info(
                "\(device.primaryPath) stays idle: the GPU of \(device.renderPath) renders for "
                    + "no connected display")
        }
    case .failure(let error):
        discoveryLog.info("display topology failed: \(error)")
        for candidate in candidates {
            let displays =
                candidate.connectedDisplays.map { "[\($0.joined(separator: ", "))]" } ?? "unread"
            discoveryLog.info(
                "candidate primary=\(candidate.primaryPath ?? "none") "
                    + "render=\(candidate.renderPath ?? "none") "
                    + "pci=\(candidate.pciAddress ?? "none") seat=\(candidate.seat ?? "none") "
                    + "displays=\(displays) boot_vga=\(candidate.isBootVGA)")
        }
    }
    return result
}

private func canonicalNodePath(_ path: String) -> String {
    guard let resolved = unsafe realpath(path, nil) else { return path }
    defer { unsafe free(resolved) }
    return unsafe String(cString: resolved)
}
