// Clearing the color programs a compositor left on its displays.
//
// The kernel keeps a plane's color pipeline and NVIDIA's output curve after the
// program that set them is gone. A compositor clears them as it disables its
// outputs, and the next one replaces them. Nothing else does: what follows a
// compositor that died, a login screen or a console, would show its colors
// through them.

import CompositorDrmC
import Glibc

enum DrmColorReset {
    /// The properties of `object` that hold a color program, with the values
    /// that clear it.
    static func changes(_ object: UInt32, _ entries: [DrmPropertyEntry])
        -> [AtomicRequestBuilder.Entry]
    {
        let neutral: [String: UInt64] = [
            "COLOR_PIPELINE": entries.first { $0.name == "COLOR_PIPELINE" }?
                .enumValue(named: "Bypass") ?? 0,
            "NV_CRTC_REGAMMA_TF": 0,
            "NV_CRTC_REGAMMA_LUT": 0,
            "NV_CRTC_REGAMMA_DIVISOR": DrmColorBlob.s3132(1),
        ]
        return entries.compactMap { entry in
            guard let value = neutral[entry.name], entry.value != value else { return nil }
            return .init(
                objectId: object, propertyId: entry.id, value: value, label: entry.name)
        }
    }

    /// Clear the color programs of the device open as `fd`, its master.
    /// Returns how many properties held one, or nil when the kernel refused.
    static func clear(fd: Int32) -> Int? {
        guard DrmCapabilities.enableAtomicModesetting(fd: fd),
            let resources = DrmResources(fd: fd), let planes = DrmPlaneResources(fd: fd),
            var builder = AtomicRequestBuilder()
        else { return nil }
        let changes =
            resources.crtcIds.flatMap {
                Self.changes($0, DrmProperties.enumerate(fd: fd, objectId: $0, kind: .crtc))
            }
            + planes.planeIds.flatMap {
                Self.changes($0, DrmProperties.enumerate(fd: fd, objectId: $0, kind: .plane))
            }
        guard !changes.isEmpty else { return 0 }
        for change in changes {
            builder.add(
                objectId: change.objectId, propertyId: change.propertyId, value: change.value,
                label: change.label)
        }
        let result = unsafe builder.commit(fd: fd, flags: UInt32(DRM_MODE_ATOMIC_ALLOW_MODESET))
        return result == 0 ? changes.count : nil
    }
}

/// Clear what a compositor that died left on the displays of `seat`, or on
/// `displays` where the session names them. Another program that shows on a
/// device already has set its own, and keeps it.
package func clearDisplayColor(seat: String, displays: [String]) {
    guard
        case .success(let topology) = discoverDisplayTopology(
            seat: seat, displays: displays, render: nil)
    else { return }
    for device in topology.devices {
        guard let fd = openAsMaster(device.primaryPath) else {
            rendererDrmLog.info("\(device.primaryPath): another program shows on it")
            continue
        }
        defer { _ = close(fd) }
        if let count = DrmColorReset.clear(fd: fd) {
            rendererDrmLog.info("\(device.primaryPath): cleared \(count) color properties")
        } else {
            rendererDrmLog.error(
                "\(device.primaryPath): clearing its color failed errno=\(rendererErrno())")
        }
    }
}

/// Open the primary node at `path`, whose first opener is its master. The seat
/// may take a moment to let go of a device that a dead compositor held.
private func openAsMaster(_ path: String) -> Int32? {
    for attempt in 0..<20 {
        if attempt > 0 { usleep(50_000) }
        let fd = unsafe open(path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { continue }
        if drmIsMaster(fd) != 0 { return fd }
        _ = close(fd)
    }
    return nil
}
