// The lease server's system on a machine: GPUs from sysfs and NVML, users
// from logind, floors through NVML.

import Glibc
import NucleusGPUPerformance
import NucleusGPUPerformanceC

final class SystemLeases: LeaseSystem {
    private let report: (String) -> Void
    /// Whether NVIDIA's management library loaded.
    private let hasNVML: Bool

    init(log: @escaping (String) -> Void) {
        report = log
        hasNVML = nucleus_nvml_open() == 0
    }

    func log(_ message: String) { report(message) }

    func device(renderNode: String) -> LeaseDevice? {
        let node = "/sys/class/drm/" + renderNode + "/device"
        guard hasNVML, let device = resolved(node), let driver = resolved(node + "/driver"),
            basename(driver) == "nvidia", let card = card(of: node)
        else { return nil }
        // NVML names a PCI device with an eight-digit domain.
        let busID = "0000" + basename(device)
        let capability = unsafe nucleus_nvml_compute_capability(busID)
        guard capability >= 0,
            let floor = ClockFloor.measured(
                computeCapability: Int(capability / 10), Int(capability % 10)),
            let seat = unsafe nucleus_drm_device_seat(card)
        else { return nil }
        defer { unsafe free(seat) }
        return LeaseDevice(
            renderNode: renderNode, busID: busID, seat: unsafe String(cString: seat), floor: floor)
    }

    func userIsActive(uid: UInt32, onSeat seat: String) -> Bool {
        unsafe nucleus_user_active_on_seat(uid, seat) == 1
    }

    func setFloor(on device: LeaseDevice) -> Bool {
        unsafe nucleus_nvml_floor(device.busID, device.floor.graphicsMHz, device.floor.memoryMHz)
            == 0
    }

    func clearFloor(busID: String) {
        guard hasNVML else { return }
        unsafe nucleus_nvml_clear(busID)
    }

    /// The card node of the GPU whose sysfs device directory is `device`.
    private func card(of device: String) -> String? {
        guard let directory = unsafe opendir(device + "/drm") else { return nil }
        defer { unsafe closedir(directory) }
        while let entry = unsafe readdir(directory) {
            let name = unsafe withUnsafeBytes(of: entry.pointee.d_name) {
                unsafe String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name.hasPrefix("card") { return name }
        }
        return nil
    }

    private func resolved(_ path: String) -> String? {
        guard let real = unsafe realpath(path, nil) else { return nil }
        defer { unsafe free(real) }
        return unsafe String(cString: real)
    }

    private func basename(_ path: String) -> String {
        String(path.split(separator: "/").last ?? "")
    }
}
