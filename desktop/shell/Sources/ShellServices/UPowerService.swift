import LinuxDBus

/// What UPower reports a battery is doing. Values match
/// `org.freedesktop.UPower.Device.State`.
package enum BatteryChargeState: UInt32, Sendable, Equatable {
    case unknown = 0
    case charging = 1
    case discharging = 2
    case empty = 3
    case fullyCharged = 4
    case pendingCharge = 5
    case pendingDischarge = 6

    /// Whether power is going in. `pendingCharge` counts: the machine is
    /// plugged in and the battery is simply not taking charge yet, which reads
    /// to a user as charging rather than as draining.
    package var isPluggedIn: Bool {
        self == .charging || self == .fullyCharged || self == .pendingCharge
    }
}

/// One reading of the aggregate battery.
package struct BatteryReading: Sendable, Equatable {
    /// Whether there is a battery at all. A desktop reports a display device
    /// that is not present, which is not an error and not zero percent.
    package var isPresent: Bool
    /// 0...100, as UPower reports it.
    package var percentage: Double
    package var state: BatteryChargeState
    /// Seconds until empty while discharging, or 0 when unknown.
    package var timeToEmptySeconds: Int64
    /// Seconds until full while charging, or 0 when unknown.
    package var timeToFullSeconds: Int64

    package init(
        isPresent: Bool = false,
        percentage: Double = 0,
        state: BatteryChargeState = .unknown,
        timeToEmptySeconds: Int64 = 0,
        timeToFullSeconds: Int64 = 0
    ) {
        self.isPresent = isPresent
        self.percentage = percentage
        self.state = state
        self.timeToEmptySeconds = timeToEmptySeconds
        self.timeToFullSeconds = timeToFullSeconds
    }

    /// Seconds until the battery reaches its destination, or `nil` when UPower
    /// has not worked it out — which it has not for the first minute or so after
    /// a state change, and never on a desktop.
    package var secondsRemaining: Int64? {
        let value = state.isPluggedIn ? timeToFullSeconds : timeToEmptySeconds
        return value > 0 ? value : nil
    }
}

/// Reads the aggregate battery from UPower and reports changes.
///
/// UPower publishes a `DisplayDevice` that already aggregates every battery on
/// the machine, which is exactly what a bar widget wants — a laptop with two
/// batteries should show one figure, and picking a device is policy the service
/// has no business inventing.
///
/// Lives on the **system** bus. Absence is a normal outcome: a machine can have
/// no UPower, or UPower with no battery, and neither is a failure to report as
/// one.
@MainActor
final class UPowerService: PowerConnection {
    static let serviceName = "org.freedesktop.UPower"
    static let displayDevicePath = "/org/freedesktop/UPower/devices/DisplayDevice"
    static let deviceInterface = "org.freedesktop.UPower.Device"

    /// The most recent reading, or `nil` before the first successful read.
    private(set) var reading: BatteryReading?

    /// Whether UPower answered at all. `false` means no service on the bus —
    /// render as absent, not as broken.
    private(set) var isAvailable = false

    /// Called after each successful read, including the first.
    var onChange: ((BatteryReading) -> Void)?

    private let connection: DBusConnection
    private var subscription: DBusSubscription?
    private var ownerSubscription: DBusSubscription?
    private(set) var isReading = false
    private var needsAnotherRead = false

    static func open() throws -> UPowerService {
        try UPowerService(connection: DBusConnection(.system))
    }

    var fileDescriptor: Int32 { connection.fileDescriptor }
    var pollEvents: Int16 { connection.pollEvents }
    func timeoutMicroseconds() -> UInt64? { connection.timeoutMicroseconds() }
    func dispatch() throws -> Bool { try connection.process() }

    init(connection: DBusConnection) {
        self.connection = connection
    }

    /// Subscribe to changes and ask for the first reading, which arrives from
    /// `dispatch()`. Waits for neither the bus nor UPower.
    ///
    /// Does not throw when UPower is absent: that is a configuration, not an
    /// error, and a caller that treated it as one would have to special-case the
    /// most ordinary failure. It throws only when the *bus* misbehaves.
    func start() throws(DBusError) {
        ownerSubscription = try connection.subscribe(
            matching: "type='signal',sender='org.freedesktop.DBus',"
                + "interface='org.freedesktop.DBus',member='NameOwnerChanged',"
                + "arg0='\(Self.serviceName)'"
        ) { [weak self] in
            self?.refresh()
        }
        subscription = try connection.subscribe(
            matching: DBusConnection.propertiesChangedRule(
                service: UPowerService.serviceName,
                path: UPowerService.displayDevicePath,
                interface: UPowerService.deviceInterface)
        ) { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    /// Re-read every property the widget displays.
    ///
    /// The whole read, not a delta: `PropertiesChanged` says something moved,
    /// and re-reading the handful of values shown is both simpler and more
    /// correct than trusting a payload that may list a property as merely
    /// invalidated.
    ///
    /// One read is in flight at a time. A change that arrives during it asks
    /// for one more, so a burst of signals ends in a reading taken after the
    /// last of them.
    func refresh() {
        guard !isReading else {
            needsAnotherRead = true
            return
        }
        do {
            try connection.readProperties(
                service: Self.serviceName, path: Self.displayDevicePath,
                interface: Self.deviceInterface
            ) { [weak self] result in
                self?.finishRead(result)
            }
            isReading = true
        } catch {
            // The connection is closed or failing, which `dispatch()` reports.
        }
    }

    private func finishRead(_ result: Result<[String: DBusPropertyValue], DBusError>) {
        isReading = false
        switch result {
        case .success(let properties):
            if let reading = BatteryReading(properties: properties) {
                isAvailable = true
                report(reading)
            }
        case .failure(let error) where error.isServiceUnavailable:
            // No UPower on this machine. Report absence once and stop
            // pretending there is a battery.
            isAvailable = false
            report(BatteryReading(isPresent: false))
        case .failure:
            // Any other failure leaves the last good reading in place: a
            // transient bus error should not blank a widget that was working.
            break
        }
        if needsAnotherRead {
            needsAnotherRead = false
            refresh()
        }
    }

    private func report(_ next: BatteryReading) {
        guard next != reading else { return }
        reading = next
        onChange?(next)
    }
}

extension BatteryReading {
    /// The reading a UPower device's properties describe, or `nil` when one it
    /// needs is missing or of another type.
    init?(properties: [String: DBusPropertyValue]) {
        guard case .boolean(let isPresent)? = properties["IsPresent"] else { return nil }
        guard isPresent else {
            self.init(isPresent: false)
            return
        }
        guard case .double(let percentage)? = properties["Percentage"],
            case .uint32(let state)? = properties["State"],
            case .int64(let timeToEmpty)? = properties["TimeToEmpty"],
            case .int64(let timeToFull)? = properties["TimeToFull"]
        else { return nil }
        self.init(
            isPresent: true, percentage: percentage,
            state: BatteryChargeState(rawValue: state) ?? .unknown,
            timeToEmptySeconds: timeToEmpty, timeToFullSeconds: timeToFull)
    }
}
