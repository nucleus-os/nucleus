import Glibc
package import WaylandWire

package func waylandArrayBytes<Element: BitwiseCopyable>(_ elements: [Element]) -> [UInt8] {
    elements.withUnsafeBytes { unsafe Array($0) }
}

package func waylandFixed(_ value: Double) -> Int32 {
    guard value.isFinite else { return 0 }
    return Int32(
        max(Double(Int32.min), min(Double(Int32.max), (value * 256).rounded(.toNearestOrEven))))
}

extension WaylandResourceHandle {
    /// Generated senders check interface, version and client first. The
    /// queue owns duplicates until the first successful send of the frame.
    package func _send(
        _ opcode: UInt16, signature: [WireKind], values: [WireValue],
        descriptors: [Int32]
    ) -> Bool {
        guard key.isLive, let client = key.connection, client.end == nil else { return false }
        var rights = WaylandRights()
        for fd in descriptors {
            let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
            guard copy >= 0 else { client.fail(.capacity); return false }
            rights.append(WaylandOwnedFileDescriptor(copy))
        }
        var transfer: WaylandCharge?
        if !descriptors.isEmpty {
            switch Interface.descriptor.wireName {
            case "wl_data_source", "ext_data_control_source_v1":
                guard let charge = reserve(.transfers) else { return false }
                transfer = charge
            default: break
            }
        }
        client.send(
            sender: key.id, opcode: opcode, signature: signature, values: values, rights: rights,
            transfer: transfer)
        return client.end == nil
    }
}
