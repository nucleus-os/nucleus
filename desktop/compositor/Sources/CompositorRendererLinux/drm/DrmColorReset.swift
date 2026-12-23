// Clearing the color programs a compositor left on its displays.
//
// The kernel keeps a plane's color pipeline and NVIDIA's output curve after the
// program that set them is gone. A compositor clears them when it gives up its
// displays, and the next one replaces them. Nothing else does: what follows,
// another desktop, a login screen or a console, would show its colors through
// them.

import CompositorDrmC
import Glibc

enum DrmColorReset {
    /// The properties of `object` that hold a color program, with the values
    /// that clear it.
    static func changes(_ object: UInt32, _ entries: [DrmPropertyEntry])
        -> [AtomicRequestBuilder.Entry]
    {
        changes(
            object, entries,
            neutral: [
                "COLOR_PIPELINE": entries.first { $0.name == "COLOR_PIPELINE" }?
                    .enumValue(named: "Bypass") ?? 0,
                "NV_CRTC_REGAMMA_TF": 0,
                "NV_CRTC_REGAMMA_LUT": 0,
                "NV_CRTC_REGAMMA_DIVISOR": DrmColorBlob.s3132(1),
            ])
    }

    /// The properties of `plane` in which NVIDIA's driver still holds the
    /// program of a color pipeline that is off, with the values that clear it.
    ///
    /// The driver keeps a pipeline's tables and matrices in the state behind
    /// its own plane properties, and empties them with the pipeline only on a
    /// plane that shows something. A plane turned off keeps them, and applies
    /// them for the next program that shows on it without pipelines.
    static func remains(_ plane: UInt32, _ entries: [DrmPropertyEntry])
        -> [AtomicRequestBuilder.Entry]
    {
        changes(
            plane, entries,
            neutral: [
                "NV_PLANE_DEGAMMA_TF": 0,
                "NV_PLANE_DEGAMMA_LUT": 0,
                "NV_PLANE_DEGAMMA_MULTIPLIER": DrmColorBlob.s3132(1),
                "NV_PLANE_LMS_CTM": 0,
                "NV_PLANE_LMS_TO_ITP_CTM": 0,
                "NV_PLANE_TMO_LUT": 0,
                "NV_PLANE_ITP_TO_LMS_CTM": 0,
                "NV_PLANE_BLEND_CTM": 0,
            ])
    }

    private static func changes(
        _ object: UInt32, _ entries: [DrmPropertyEntry], neutral: [String: UInt64]
    ) -> [AtomicRequestBuilder.Entry] {
        entries.compactMap { entry in
            guard let value = neutral[entry.name], entry.value != value else { return nil }
            return .init(
                objectId: object, propertyId: entry.id, value: value, label: entry.name)
        }
    }

    /// Clear the color programs of the device open as `fd`, its master.
    /// Returns how many properties held one, or nil when the kernel refused.
    static func clear(fd: Int32) -> Int? {
        guard DrmCapabilities.enableAtomicModesetting(fd: fd),
            let resources = DrmResources(fd: fd), let planes = DrmPlaneResources(fd: fd)
        else { return nil }
        func entries(_ plane: UInt32) -> [DrmPropertyEntry] {
            DrmProperties.enumerate(fd: fd, objectId: plane, kind: .plane)
        }
        let programs =
            resources.crtcIds.flatMap {
                changes($0, DrmProperties.enumerate(fd: fd, objectId: $0, kind: .crtc))
            } + planes.planeIds.flatMap { changes($0, entries($0)) }
        guard commit(programs, fd: fd) else { return nil }
        // The driver shows what remains once the pipeline is off, and takes
        // changes to it only from a client without color pipelines.
        let remaining = planes.planeIds.flatMap { remains($0, entries($0)) }
        guard !remaining.isEmpty else { return programs.count }
        let pipelines = DrmCapabilities.clientCapPlaneColorPipeline
        DrmCapabilities.setClientCap(fd: fd, capability: pipelines, value: 0)
        defer { DrmCapabilities.setClientCap(fd: fd, capability: pipelines) }
        // It ignores them from any other without an error.
        guard commit(remaining, fd: fd),
            planes.planeIds.allSatisfy({ remains($0, entries($0)).isEmpty })
        else { return nil }
        return programs.count + remaining.count
    }

    private static func commit(_ changes: [AtomicRequestBuilder.Entry], fd: Int32) -> Bool {
        guard !changes.isEmpty else { return true }
        guard var builder = AtomicRequestBuilder() else { return false }
        for change in changes {
            builder.add(
                objectId: change.objectId, propertyId: change.propertyId, value: change.value,
                label: change.label)
        }
        return unsafe builder.commit(fd: fd, flags: UInt32(DRM_MODE_ATOMIC_ALLOW_MODESET)) == 0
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
