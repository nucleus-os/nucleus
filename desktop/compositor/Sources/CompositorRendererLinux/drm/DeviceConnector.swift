/// An output of the session's display devices: the device's place among them
/// and its connector. The kernel numbers connector objects within each device,
/// so two devices can each have a connector 773, and an output's ID carries
/// its device beside the connector. Connector names such as `HDMI-A-1` are
/// numbered across every device, so a name alone still names one output.
struct DeviceConnector: Hashable, Sendable {
    /// The device's place among the presenter's display devices, in the order
    /// they were opened.
    let device: Int
    /// The connector's DRM object ID on that device.
    let connector: UInt32

    init(device: Int, connector: UInt32) {
        precondition(device >= 0 && device <= Int(UInt32.max), "no such display device")
        self.device = device
        self.connector = connector
    }

    /// The output an ID names.
    init(outputID: UInt64) {
        device = Int(outputID >> 32)
        connector = UInt32(truncatingIfNeeded: outputID)
    }

    /// The output's ID, which the desktop names it by.
    var outputID: UInt64 { UInt64(device) << 32 | UInt64(connector) }
}
