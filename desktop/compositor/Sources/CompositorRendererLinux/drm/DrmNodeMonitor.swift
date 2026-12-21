//
// udev's reports of the DRM nodes that come, change and go. Reading a report
// touches no device, so the main thread drains them and the device each
// names is read elsewhere.

import CompositorDrmC
import Glibc

/// What udev reported of a DRM node.
package struct DrmNodeEvent: Sendable, Equatable {
    package enum Action: Sendable, Equatable {
        /// The node appeared.
        case added
        /// A connector of the node's device changed: a display connected,
        /// left or changed what it offers.
        case hotplug
        /// The node is gone, and its device with it.
        case removed
    }

    package let action: Action
    /// The node's path, as `/dev/dri/card1`.
    package let path: String
    /// The seat udev assigns the node: its `ID_SEAT`, or `seat0` when it
    /// names none.
    package let seat: String

    package init(action: Action, path: String, seat: String) {
        self.action = action
        self.path = path
        self.seat = seat
    }
}

/// Hears udev's reports of the DRM primary and render nodes.
@MainActor
@safe package final class DrmNodeMonitor {
    private let udev: OpaquePointer
    private let monitor: OpaquePointer

    package init?() {
        guard let udev = unsafe udev_new() else { return nil }
        guard let monitor = unsafe udev_monitor_new_from_netlink(udev, "udev") else {
            unsafe udev_unref(udev)
            return nil
        }
        let filtered = unsafe udev_monitor_filter_add_match_subsystem_devtype(
            monitor, "drm", "drm_minor")
        guard filtered >= 0, unsafe udev_monitor_enable_receiving(monitor) >= 0 else {
            unsafe udev_monitor_unref(monitor)
            unsafe udev_unref(udev)
            return nil
        }
        unsafe self.udev = udev
        unsafe self.monitor = monitor
    }

    isolated deinit {
        unsafe udev_monitor_unref(monitor)
        unsafe udev_unref(udev)
    }

    /// Readable while a report waits.
    package var fileDescriptor: Int32 { unsafe udev_monitor_get_fd(monitor) }

    /// Every report that waits, oldest first. A change that is no hotplug,
    /// such as a lease, is left out.
    package func drain() -> [DrmNodeEvent] {
        var events: [DrmNodeEvent] = []
        while let device = unsafe udev_monitor_receive_device(monitor) {
            defer { unsafe udev_device_unref(device) }
            guard let node = unsafe udev_device_get_devnode(device) else { continue }
            let path = unsafe String(cString: node)
            let action: DrmNodeEvent.Action
            switch unsafe udev_device_get_action(device).map({ unsafe String(cString: $0) }) {
            case "add": action = .added
            case "remove": action = .removed
            case "change":
                guard unsafe property("HOTPLUG", of: device) == "1" else { continue }
                action = .hotplug
            default: continue
            }
            events.append(
                DrmNodeEvent(
                    action: action, path: path,
                    seat: unsafe property("ID_SEAT", of: device) ?? "seat0"))
        }
        return events
    }

    private func property(_ name: String, of device: OpaquePointer) -> String? {
        unsafe udev_device_get_property_value(device, name).map { unsafe String(cString: $0) }
    }
}
