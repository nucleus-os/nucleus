//
// The GBM device over a DRM descriptor (`GbmDeviceLifetime`, which retains
// Drm's `DrmDeviceLifetime`) and GBM buffer objects (`GbmBuffer`),
// each retaining its parent. On top of them sits the
// `drmGetDevices2`-based enumeration and a connector-aware selection policy.
//
// The policy half (candidate filtering + selection) is pure and value-typed, so
// it is exercised against synthetic candidates with no DRM hardware. The
// `enumerate()` half drives real libdrm and runs only where `/dev/dri` exists.

import Glibc
import CompositorDrmC
import NucleusDiagnostics
internal import NucleusSynchronization
import Drm

// MARK: - Resource owners

/// Owns a `gbm_device` over a DRM descriptor it retains. Every buffer object
/// retains this, so the GBM device ends after the last of them.
///
/// The renderer allocates its buffers here while the display allocates cursors
/// and either lets buffers go. GBM promises nothing about calls from several
/// threads, so each that allocates or frees on the device goes by itself.
@safe final class GbmDeviceLifetime: Sendable {
    private nonisolated(unsafe) let handle: OpaquePointer
    private let allocator = Lock<Void>(())
    let drm: DrmDeviceLifetime

    init?(drm: DrmDeviceLifetime) {
        guard let device = unsafe gbm_create_device(drm.fileDescriptor) else { return nil }
        unsafe self.handle = device
        self.drm = drm
    }

    /// The buffer object `allocate` makes on this device, or nil when it
    /// makes none.
    func makeBuffer(_ allocate: (OpaquePointer) -> OpaquePointer?) -> GbmBuffer? {
        nonisolated(unsafe) var created: OpaquePointer?
        allocator.withLock { _ in unsafe created = allocate(handle) }
        return unsafe created.map { unsafe GbmBuffer(adopting: $0, device: self) }
    }

    fileprivate func destroy(_ bo: OpaquePointer) {
        nonisolated(unsafe) let bo = unsafe bo
        allocator.withLock { _ in unsafe gbm_bo_destroy(bo) }
    }

    /// Backend name (e.g. "drm") for diagnostics, or nil if unavailable.
    var backendName: String? {
        guard let name = unsafe gbm_device_get_backend_name(handle) else { return nil }
        return unsafe String(cString: name)
    }

    deinit { unsafe gbm_device_destroy(handle) }
}

/// Owns a `gbm_bo` and retains the GBM device it was allocated on.
///
/// The handle never changes, and any thread can release the buffer. Writing
/// or mapping its memory is up to the one owner that does.
@safe final class GbmBuffer: Sendable {
    nonisolated(unsafe) let handle: OpaquePointer
    let device: GbmDeviceLifetime

    /// Adopt `bo`, which `device` allocated.
    fileprivate init(adopting bo: OpaquePointer, device: GbmDeviceLifetime) {
        unsafe self.handle = bo
        self.device = device
    }

    deinit { unsafe device.destroy(handle) }
}

// MARK: - Enumeration + selection policy (pure, hardware-independent)

/// A DRM device matched during enumeration: the node paths plus the PCI identity
/// the selection policy and downstream Vulkan device matching key on. Value type,
/// copied out of the libdrm `drmDevice` records before they are freed.
struct DrmDeviceCandidate: Sendable, Equatable {
    var renderPath: String
    var primaryPath: String?
    var vendorId: UInt16
    var deviceId: UInt16
    var pciDomain: UInt16
    var pciBus: UInt8
    var pciDev: UInt8
    var pciFunc: UInt8
    /// Connected connectors exposing at least one usable mode. Nil means the
    /// primary node could not be probed before seat acquisition.
    var connectedDisplayCount: Int?
    /// Linux PCI boot-display hint used only when connector topology does not
    /// identify a unique scanout GPU.
    var isBootVGA: Bool

    /// `DDDD:BB:DD.F` PCI address, for diagnostics.
    var pciAddress: String {
        func hex(_ v: UInt64, _ width: Int) -> String {
            let s = String(v, radix: 16)
            return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
        }
        return
            "\(hex(UInt64(pciDomain), 4)):\(hex(UInt64(pciBus), 2)):\(hex(UInt64(pciDev), 2)).\(hex(UInt64(pciFunc), 1))"
    }
}

/// Why device selection produced no display and render device.
package enum DrmSelectionError: Error, Equatable, CustomStringConvertible {
    /// `drmGetDevices2` returned a negative errno.
    case enumerationFailed
    /// No PCI GPU exposed a render node.
    case noCandidate
    /// More than one GPU matched and nothing named one.
    case ambiguousCandidate(count: Int)
    /// The named render node is not a GPU's.
    case notAGPURenderNode(String)
    /// The GPU chosen to display on has no primary node.
    case noPrimaryNode(render: String)
    /// The named display device has no GPU of its own to render on, as a
    /// virtual display does not: a render device must be named with it.
    case displayHasNoRenderNode(String)
    /// The named display device belongs to the GPU of `gpu`, and another GPU
    /// was named to render: a GPU renders only for the displays it drives.
    case displayBelongsToAnotherGPU(display: String, gpu: String, render: String)
    /// The named GPU drives no display while the GPUs of `displayGPUs` do: a
    /// GPU renders only for the displays it drives.
    case renderGPUDrivesNoDisplay(render: String, displayGPUs: [String])

    package var description: String {
        switch self {
        case .enumerationFailed: "DRM device enumeration failed"
        case .noCandidate: "no GPU exposes a DRM render node"
        case .ambiguousCandidate(let count):
            "\(count) GPUs could drive the session; name one with --display-device or --render-device"
        case .notAGPURenderNode(let path): "\(path) is not a GPU's DRM render node"
        case .noPrimaryNode(let render): "the GPU of \(render) has no primary node to display on"
        case .displayHasNoRenderNode(let display):
            "\(display) has no GPU of its own; name the GPU to render on with --render-device"
        case .displayBelongsToAnotherGPU(let display, let gpu, let render):
            "\(display) is driven by the GPU of \(gpu), not by \(render). Nucleus renders on "
                + "the GPU that drives the display: name --render-device \(gpu) or leave it out"
        case .renderGPUDrivesNoDisplay(let render, let displayGPUs):
            "the GPU of \(render) drives no display; the GPU of "
                + "\(displayGPUs.joined(separator: " and of ")) does. Nucleus renders on the GPU "
                + "that drives the display: name that GPU with --render-device or leave it out"
        }
    }
}

/// Apply the Nucleus selection policy to already-enumerated candidates: the
/// unique GPU, else the unique GPU driving a connected display, else the
/// unique PCI boot VGA device. Truly ambiguous multi-display, multi-GPU
/// configurations fail closed.
func selectDrmDevice(
    from candidates: [DrmDeviceCandidate]
) -> Result<DrmDeviceCandidate, DrmSelectionError> {
    switch candidates.count {
    case 0: return .failure(.noCandidate)
    case 1: return .success(candidates[0])
    default: break
    }
    let connected = candidates.filter { ($0.connectedDisplayCount ?? 0) > 0 }
    if connected.count == 1 { return .success(connected[0]) }
    let remaining = connected.isEmpty ? candidates : connected
    let boot = remaining.filter(\.isBootVGA)
    if boot.count == 1 { return .success(boot[0]) }
    return .failure(.ambiguousCandidate(count: remaining.count))
}

/// Resolve the device a session displays on and the GPU it renders on from
/// what the configuration names, as canonical node paths. A GPU renders only
/// for the displays it drives itself, or for a display device with no GPU of
/// its own, such as a virtual display or a USB dock, which takes a copy of
/// each frame. Rendering for another GPU's display is refused here, before
/// the session takes its seat:
/// - both named: the render node must be a GPU's, and the display device
///   that GPU's own or one with no GPU;
/// - only the render node: that GPU displays too, and must drive a display
///   when another GPU does;
/// - only the display device: it must be a GPU, which renders too;
/// - neither: the selection policy chooses the GPU, which does both.
func resolveDrmDevices(
    from candidates: [DrmDeviceCandidate],
    display: String?, render: String?
) -> Result<DrmDiscovery, DrmSelectionError> {
    let gpu: DrmDeviceCandidate
    if let render {
        guard let named = candidates.first(where: { $0.renderPath == render }) else {
            return .failure(.notAGPURenderNode(render))
        }
        if let display {
            if let owner = candidates.first(where: { $0.primaryPath == display }),
                owner.renderPath != render
            {
                return .failure(
                    .displayBelongsToAnotherGPU(
                        display: display, gpu: owner.renderPath, render: render))
            }
            return .success(DrmDiscovery(primaryPath: display, renderPath: render))
        }
        if named.connectedDisplayCount == 0 {
            let displayGPUs = candidates.filter { ($0.connectedDisplayCount ?? 0) > 0 }
            if !displayGPUs.isEmpty {
                return .failure(
                    .renderGPUDrivesNoDisplay(
                        render: render, displayGPUs: displayGPUs.map(\.renderPath)))
            }
        }
        gpu = named
    } else if let display {
        guard let owner = candidates.first(where: { $0.primaryPath == display }) else {
            return .failure(.displayHasNoRenderNode(display))
        }
        gpu = owner
    } else {
        switch selectDrmDevice(from: candidates) {
        case .success(let selected): gpu = selected
        case .failure(let error): return .failure(error)
        }
    }
    guard let primary = gpu.primaryPath else {
        return .failure(.noPrimaryNode(render: gpu.renderPath))
    }
    return .success(DrmDiscovery(primaryPath: primary, renderPath: gpu.renderPath))
}

// MARK: - libdrm enumeration

enum DrmDeviceEnumerator {
    /// Walk DRM devices via `drmGetDevices2` and project the PCI GPUs that expose
    /// a render node into value-typed candidates (PCI bus + render node
    /// required). Returns the enumeration
    /// errno path as `.failure(.enumerationFailed)`.
    static func enumerate() -> Result<[DrmDeviceCandidate], DrmSelectionError> {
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
            guard unsafe d.bustype == DRM_BUS_PCI else { continue }
            guard let pciDevice = unsafe d.deviceinfo.pci else { continue }
            guard let pciBus = unsafe d.businfo.pci else { continue }
            guard unsafe (d.available_nodes & (1 << DRM_NODE_RENDER)) != 0 else { continue }
            guard let renderC = unsafe d.nodes[Int(DRM_NODE_RENDER)] else { continue }

            let primary: String?
            if unsafe (d.available_nodes & (1 << DRM_NODE_PRIMARY)) != 0,
                let primaryC = unsafe d.nodes[Int(DRM_NODE_PRIMARY)]
            {
                primary = unsafe String(cString: primaryC)
            } else {
                primary = nil
            }

            let candidate = unsafe DrmDeviceCandidate(
                renderPath: String(cString: renderC),
                primaryPath: primary,
                vendorId: pciDevice.pointee.vendor_id,
                deviceId: pciDevice.pointee.device_id,
                pciDomain: pciBus.pointee.domain,
                pciBus: pciBus.pointee.bus,
                pciDev: pciBus.pointee.dev,
                pciFunc: pciBus.pointee.func,
                connectedDisplayCount: primary.flatMap(Self.connectedDisplayCount),
                isBootVGA: Self.isBootVGA(
                    domain: pciBus.pointee.domain, bus: pciBus.pointee.bus,
                    device: pciBus.pointee.dev, function: pciBus.pointee.func))
            candidates.append(candidate)
        }
        return .success(candidates)
    }

    private static func connectedDisplayCount(primaryPath: String) -> Int? {
        guard let device = DrmDeviceLifetime(openingNode: primaryPath) else { return nil }
        let fd = device.fileDescriptor
        guard let resources = unsafe drmModeGetResources(fd) else { return nil }
        defer { unsafe drmModeFreeResources(resources) }
        var count = 0
        let connectorCount = unsafe Int(resources.pointee.count_connectors)
        for index in 0..<connectorCount {
            let connectorID = unsafe resources.pointee.connectors[index]
            guard let connector = unsafe drmModeGetConnector(fd, connectorID) else {
                continue
            }
            defer { unsafe drmModeFreeConnector(connector) }
            if unsafe connector.pointee.connection == DRM_MODE_CONNECTED,
                unsafe connector.pointee.count_modes > 0
            {
                count += 1
            }
        }
        return count
    }

    private static func isBootVGA(domain: UInt16, bus: UInt8, device: UInt8, function: UInt8)
        -> Bool
    {
        func hex(_ value: UInt64, width: Int) -> String {
            let raw = String(value, radix: 16)
            return String(repeating: "0", count: max(0, width - raw.count)) + raw
        }
        let address =
            "\(hex(UInt64(domain), width: 4)):\(hex(UInt64(bus), width: 2)):\(hex(UInt64(device), width: 2)).\(hex(UInt64(function), width: 1))"
        let path = "/sys/bus/pci/devices/\(address)/boot_vga"
        let descriptor = path.withCString { unsafe open($0, O_RDONLY | O_CLOEXEC) }
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var value: UInt8 = 0
        return unsafe read(descriptor, &value, 1) == 1 && value == 0x31
    }
}

// MARK: - Compositor bring-up discovery entry

private func logDrmDiscover(_ message: String) {
    NucleusLogger(subsystem: "drm-discover").info(message)
}

/// The DRM device nodes selected for compositor bring-up.
package struct DrmDiscovery: Sendable, Equatable {
    /// Primary (card) node the seat opens for KMS.
    package let primaryPath: String
    /// Render node of the GPU the renderer runs on; its `dev_t` seeds DMA-BUF
    /// feedback.
    package let renderPath: String
}

/// Discover the devices for compositor bring-up: enumerate PCI GPUs through
/// libdrm and resolve the named display and render devices against them (see
/// `resolveDrmDevices`). Paths are compared canonically, so a
/// `/dev/dri/by-path` link names its node. Nothing is opened but each GPU's
/// primary node, briefly, to count its connected displays.
package func discoverDrmDevices(
    display: String?, render: String?
) -> Result<DrmDiscovery, DrmSelectionError> {
    guard case .success(let candidates) = DrmDeviceEnumerator.enumerate() else {
        return .failure(.enumerationFailed)
    }
    let result = resolveDrmDevices(
        from: candidates, display: display.map(canonicalNodePath),
        render: render.map(canonicalNodePath))
    switch result {
    case .success(let devices):
        logDrmDiscover("display=\(devices.primaryPath) render=\(devices.renderPath)")
    case .failure(let error):
        logDrmDiscover("DRM device selection failed: \(error)")
        for candidate in candidates {
            let displays = candidate.connectedDisplayCount.map(String.init) ?? "unknown"
            logDrmDiscover(
                "candidate pci=\(candidate.pciAddress) render=\(candidate.renderPath) primary=\(candidate.primaryPath ?? "none") connected_displays=\(displays) boot_vga=\(candidate.isBootVGA)"
            )
        }
    }
    return result
}

private func canonicalNodePath(_ path: String) -> String {
    guard let resolved = unsafe realpath(path, nil) else { return path }
    defer { unsafe free(resolved) }
    return unsafe String(cString: resolved)
}
