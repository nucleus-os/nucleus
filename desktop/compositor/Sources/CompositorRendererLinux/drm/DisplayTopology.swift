//
// The display devices a session drives and the GPU that renders for each,
// resolved from what enumeration found and what the session names. The
// resolution is pure and value-typed, so it is tested against synthetic
// candidates with no DRM hardware. `DisplayTopologyDiscovery.swift`
// enumerates the real devices.

/// A DRM device enumeration found: a GPU, which has a render node, or a
/// display device without a GPU of its own, such as vkms or a USB dock.
struct DrmDeviceCandidate: Sendable, Equatable {
    /// The primary node, which scans out, or nil for a GPU that only renders.
    var primaryPath: String?
    /// The render node, or nil for a display device without a GPU.
    var renderPath: String?
    /// The PCI address, `DDDD:BB:DD.F`, of a device on the PCI bus.
    var pciAddress: String?
    /// The udev seat the primary node belongs to, or nil without a primary
    /// node or before udev has assigned one.
    var seat: String?
    /// Whether the firmware displayed its boot screen on this GPU, PCI's
    /// `boot_vga`.
    var isBootVGA: Bool = false
}

/// The display devices a session drives and the GPU that renders for each.
///
/// The GPU that drives a display renders for it. A display device without a
/// GPU of its own takes a copy of each frame from the copying GPU. The
/// session renders on every GPU that renders for a connected display, its
/// ``gpus``, and each drives every device it renders for.
package struct DisplayTopology: Sendable, Equatable {
    /// A display device of the session's seat.
    package struct DisplayDevice: Sendable, Equatable {
        /// Its primary node.
        package let primaryPath: String
        /// The render node of the GPU that renders for it: its own GPU's, or
        /// the copying GPU's when it has none.
        package let renderPath: String
        /// Whether ``renderPath`` is its own GPU's.
        package let hasOwnGPU: Bool
        /// The PCI address of its own GPU, or nil off the PCI bus.
        package let pciAddress: String?
        /// Whether the firmware displayed its boot screen here.
        package let isBootVGA: Bool
        /// Its connected displays by connector name, or nil when its primary
        /// node could not be read.
        package let displays: [String]?
    }

    /// A GPU the session renders on.
    package struct RenderingGPU: Sendable, Equatable {
        /// Its render node.
        package let renderPath: String
        /// The display devices it renders for, which it drives, in
        /// ``DisplayTopology/devices``' order.
        package let devices: [DisplayDevice]
    }

    /// The session's display devices: in the order the session named them,
    /// or else the GPUs' own, the boot GPU's first and then by PCI address,
    /// followed by those without a GPU.
    package let devices: [DisplayDevice]
    /// The render node of the GPU that renders for the devices without a GPU
    /// of their own, or nil when the session has none.
    package let copyingGPU: String?
    /// The render node of the session's primary GPU, which serves what no
    /// display asks for.
    package let primaryGPU: String

    /// The GPUs the session renders on, the primary GPU first and then in
    /// ``devices``' order: it and every GPU that renders for a connected
    /// display. A GPU that renders for none stays idle.
    package var gpus: [RenderingGPU] {
        var paths = [primaryGPU]
        for device in devices where !(device.displays ?? []).isEmpty {
            if !paths.contains(device.renderPath) { paths.append(device.renderPath) }
        }
        return paths.map { path in
            RenderingGPU(renderPath: path, devices: devices.filter { $0.renderPath == path })
        }
    }
}

/// Why a session has no display topology.
package enum DisplayTopologyError: Error, Equatable, CustomStringConvertible {
    /// `drmGetDevices2` or udev failed.
    case enumerationFailed
    /// The seat has no display device.
    case noDisplayDevice(seat: String)
    /// The named path is no DRM device's primary node.
    case notADisplayDevice(String)
    /// The named display device belongs to `seat`, not to the session's.
    case displayDeviceOnAnotherSeat(String, seat: String, session: String)
    /// The same display device was named twice.
    case displayDeviceNamedTwice(String)
    /// The named render node is not a GPU's.
    case notAGPURenderNode(String)
    /// The display device has no GPU of its own, and no GPU of the session
    /// drives a display to render for it: one must be named.
    case displayHasNoRenderNode(String)
    /// The named display device belongs to the GPU of `gpu`, and another GPU
    /// was named to render: a GPU renders only for the displays it drives.
    case displayBelongsToAnotherGPU(display: String, gpu: String, render: String)
    /// A GPU was named to render for display devices without a GPU of their
    /// own, and the session has none. The GPUs of `displayGPUs` render for
    /// the session's displays.
    case nothingToRenderFor(render: String, displayGPUs: [String])

    package var description: String {
        switch self {
        case .enumerationFailed: "DRM device enumeration failed"
        case .noDisplayDevice(let seat): "\(seat) has no display device"
        case .notADisplayDevice(let path): "\(path) is not a DRM display device"
        case .displayDeviceOnAnotherSeat(let path, let seat, let session):
            "\(path) belongs to \(seat), not to the session's \(session)"
        case .displayDeviceNamedTwice(let path): "--display-device names \(path) twice"
        case .notAGPURenderNode(let path): "\(path) is not a GPU's DRM render node"
        case .displayHasNoRenderNode(let display):
            "\(display) has no GPU of its own; name the GPU to render on with --render-device"
        case .displayBelongsToAnotherGPU(let display, let gpu, let render):
            "\(display) is driven by the GPU of \(gpu), not by \(render). Bitmeadow renders on "
                + "the GPU that drives the display: leave --render-device out"
        case .nothingToRenderFor(let render, let displayGPUs):
            "the GPU of \(render) is named to render for display devices without a GPU of "
                + "their own, and the session has none"
                + (displayGPUs.isEmpty
                    ? ""
                    : ": the GPU of \(displayGPUs.joined(separator: " and of ")) renders for "
                        + "the session's displays")
                + ". Leave --render-device out"
        }
    }
}

/// Validate a session's device choices without opening any primary node.
/// Every selected device has a canonical primary path on this seat.
///
/// - `displays` limits the session to the named display devices, each of
///   the seat and named once. Without any, the session takes every display
///   device of the seat.
/// - `render` names the GPU that renders for display devices without a GPU
///   of their own, and a session with none of those refuses it. Without it,
///   the boot GPU among the session's GPUs that drive a display takes that
///   role, else the first by PCI address, else the same among every GPU of
///   the session.
func selectDisplayDevices(
    from candidates: [DrmDeviceCandidate], seat: String,
    displays named: [String], render: String?
) -> Result<DisplaySelection, DisplayTopologyError> {
    var session: [DrmDeviceCandidate] = []
    for path in named {
        guard !session.contains(where: { $0.primaryPath == path }) else {
            return .failure(.displayDeviceNamedTwice(path))
        }
        guard let candidate = candidates.first(where: { $0.primaryPath == path }) else {
            return .failure(.notADisplayDevice(path))
        }
        guard candidate.seat == seat else {
            return .failure(
                .displayDeviceOnAnotherSeat(path, seat: candidate.seat ?? "no seat", session: seat))
        }
        session.append(candidate)
    }
    if let render, !candidates.contains(where: { $0.renderPath == render }) {
        return .failure(.notAGPURenderNode(render))
    }
    if named.isEmpty {
        let seatDevices = candidates.filter { $0.primaryPath != nil && $0.seat == seat }
        session =
            seatDevices.filter { $0.renderPath != nil }.sorted(by: precedes)
            + seatDevices.filter { $0.renderPath == nil }.sorted {
                $0.primaryPath! < $1.primaryPath!
            }
    }
    guard !session.isEmpty else { return .failure(.noDisplayDevice(seat: seat)) }

    let gpus = session.filter { $0.renderPath != nil }
    let withoutGPU = session.filter { $0.renderPath == nil }
    if let render {
        guard !withoutGPU.isEmpty else {
            if let other = gpus.first(where: { $0.renderPath != render }), !named.isEmpty {
                return .failure(
                    .displayBelongsToAnotherGPU(
                        display: other.primaryPath!, gpu: other.renderPath!, render: render))
            }
            return .failure(
                .nothingToRenderFor(render: render, displayGPUs: gpus.compactMap(\.renderPath)))
        }
    } else if gpus.isEmpty, let first = withoutGPU.first {
        return .failure(.displayHasNoRenderNode(first.primaryPath!))
    }
    return .success(DisplaySelection(devices: session, named: !named.isEmpty, render: render))
}

/// A validated inventory. Connected displays are only known after activation.
package struct DisplaySelection: Sendable, Equatable {
    fileprivate let devices: [DrmDeviceCandidate]
    fileprivate let named: Bool
    fileprivate let render: String?

    var primaryPaths: [String] { devices.map { $0.primaryPath! } }

    /// Read each selected node once. Prefer a GPU with a connected display
    /// for copying, even when the primary GPU was selected by name.
    func resolve(readDisplays: (String) -> [String]?) -> DisplayTopology {
        let observed = devices.map { (device: $0, displays: readDisplays($0.primaryPath!)) }
        let copyingGPU: String?
        if let render {
            copyingGPU = render
        } else if devices.contains(where: { $0.renderPath == nil }) {
            let gpus = observed.filter { $0.device.renderPath != nil }
                .sorted { precedes($0.device, $1.device) }
            let best = gpus.first { !($0.displays ?? []).isEmpty } ?? gpus[0]
            copyingGPU = best.device.renderPath
        } else {
            copyingGPU = nil
        }

        let resolved = observed.map { candidate, displays in
            DisplayTopology.DisplayDevice(
                primaryPath: candidate.primaryPath!,
                renderPath: candidate.renderPath ?? copyingGPU!,
                hasOwnGPU: candidate.renderPath != nil,
                pciAddress: candidate.pciAddress,
                isBootVGA: candidate.isBootVGA,
                displays: displays)
        }
        let lit = { (device: DisplayTopology.DisplayDevice) in !(device.displays ?? []).isEmpty }
        let lead =
            named
            ? resolved[0]
            : resolved.first { $0.hasOwnGPU && lit($0) } ?? resolved.first { lit($0) }
                ?? resolved[0]
        return DisplayTopology(
            devices: resolved, copyingGPU: copyingGPU, primaryGPU: lead.renderPath)
    }
}

/// The boot GPU first, then by PCI address, devices on the PCI bus before
/// the rest, then by primary node.
private func precedes(_ a: DrmDeviceCandidate, _ b: DrmDeviceCandidate) -> Bool {
    if a.isBootVGA != b.isBootVGA { return a.isBootVGA }
    switch (a.pciAddress, b.pciAddress) {
    case (let left?, let right?) where left != right: return left < right
    case (.some, nil): return true
    case (nil, .some): return false
    default: return (a.primaryPath ?? "") < (b.primaryPath ?? "")
    }
}
