import Glibc
import LinuxDBus
import LinuxDBusTestSupport
import Testing

@testable import ShellServices

/// UPower's name and display device on a test's bus, reporting the battery the
/// test gives it.
@MainActor
private final class FakeUPower {
    var battery: BatteryReading
    private(set) var reads = 0
    let connection: SDBusConnection
    private var registration: SDBusObjectRegistration?

    init(on bus: PrivateMessageBus, battery: BatteryReading) throws {
        self.battery = battery
        connection = try bus.open()
        registration = try connection.registerFallback(
            path: UPowerService.displayDevicePath
        ) { [weak self] message in
            guard let self, message.member == "GetAll",
                message.readString() == UPowerService.deviceInterface
            else {
                return message.replyError(
                    name: "org.freedesktop.DBus.Error.InvalidArgs",
                    message: "invalid fixture call")
            }
            reads += 1
            // Not the initializer's parameter, which never changes.
            let current = self.battery
            return message.reply { Self.write(current, to: &$0) }
        }
        let claimed = try connection.call(
            service: "org.freedesktop.DBus", path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus", member: "RequestName",
            encode: {
                $0.string(UPowerService.serviceName)
                return $0.uint32(0)
            },
            decode: { $0.readUInt32() })
        try #require(claimed == 1, "the fixture owns UPower's name")
    }

    private static func write(
        _ battery: BatteryReading, to writer: inout SDBusMessageWriter
    ) -> Int32 {
        func entry(
            _ name: String, _ signature: String, in writer: inout SDBusMessageWriter,
            _ value: (inout SDBusMessageWriter) -> Int32
        ) {
            writer.container(type: CChar(UInt8(ascii: "e")), signature: "sv") {
                $0.string(name)
                return $0.variant(signature: signature, value)
            }
        }
        return writer.container(type: CChar(UInt8(ascii: "a")), signature: "{sv}") { writer in
            entry("IsPresent", "b", in: &writer) { $0.boolean(battery.isPresent) }
            entry("Percentage", "d", in: &writer) { $0.double(battery.percentage) }
            entry("State", "u", in: &writer) { $0.uint32(battery.state.rawValue) }
            entry("TimeToEmpty", "x", in: &writer) { $0.int64(battery.timeToEmptySeconds) }
            entry("TimeToFull", "x", in: &writer) { $0.int64(battery.timeToFullSeconds) }
            return writer.result
        }
    }
}

/// UPower's readings, and the service against a private bus where a fixture
/// answers as UPower or nothing does. The machine's own battery plays no part.
@MainActor
@Suite struct UPowerServiceTests {
    private let bus: PrivateMessageBus

    init() throws {
        bus = try PrivateMessageBus()
    }

    private static let discharging = BatteryReading(
        isPresent: true, percentage: 62.5, state: .discharging,
        timeToEmptySeconds: 3600, timeToFullSeconds: 0)

    // MARK: - Charge state

    /// Plugged in covers more than `charging`. A full battery on mains is not
    /// draining, and `pendingCharge` means plugged in but not yet drawing —
    /// treating either as discharging would show a laptop on mains as on
    /// battery.
    @Test func pluggedInCoversEveryMainsState() {
        #expect(BatteryChargeState.charging.isPluggedIn)
        #expect(BatteryChargeState.fullyCharged.isPluggedIn)
        #expect(BatteryChargeState.pendingCharge.isPluggedIn)

        #expect(!BatteryChargeState.discharging.isPluggedIn)
        #expect(!BatteryChargeState.empty.isPluggedIn)
        #expect(!BatteryChargeState.unknown.isPluggedIn)
    }

    @Test func stateValuesMatchTheProtocol() {
        // These are UPower's own numbers; a widget reading the wrong one shows
        // the wrong state, silently.
        #expect(BatteryChargeState(rawValue: 1) == .charging)
        #expect(BatteryChargeState(rawValue: 2) == .discharging)
        #expect(BatteryChargeState(rawValue: 4) == .fullyCharged)
        #expect(BatteryChargeState(rawValue: 99) == nil)
    }

    // MARK: - Readings

    /// The remaining time depends on which way the charge is going, and UPower
    /// reports zero for "not worked out yet" rather than omitting it.
    @Test func remainingTimeFollowsTheDirectionOfCharge() {
        let discharging = BatteryReading(
            isPresent: true, percentage: 50, state: .discharging,
            timeToEmptySeconds: 3600, timeToFullSeconds: 0)
        #expect(discharging.secondsRemaining == 3600)

        let charging = BatteryReading(
            isPresent: true, percentage: 50, state: .charging,
            timeToEmptySeconds: 0, timeToFullSeconds: 1800)
        #expect(charging.secondsRemaining == 1800)
    }

    @Test func anUnknownEstimateIsNilRatherThanZero() {
        let reading = BatteryReading(
            isPresent: true, percentage: 50, state: .discharging,
            timeToEmptySeconds: 0)
        #expect(reading.secondsRemaining == nil, "zero means unknown, not imminent")
    }

    @Test func anAbsentBatteryIsNotZeroPercent() {
        let reading = BatteryReading(isPresent: false)
        #expect(!reading.isPresent)
        #expect(reading.secondsRemaining == nil)
    }

    @Test func aDevicesPropertiesMakeAReading() {
        var properties: [String: DBusPropertyValue] = [
            "IsPresent": .boolean(true), "Percentage": .double(62.5), "State": .uint32(2),
            "TimeToEmpty": .int64(3600), "TimeToFull": .int64(0),
        ]
        #expect(
            BatteryReading(properties: properties)
                == BatteryReading(
                    isPresent: true, percentage: 62.5, state: .discharging,
                    timeToEmptySeconds: 3600, timeToFullSeconds: 0))

        properties["State"] = .uint32(99)
        #expect(BatteryReading(properties: properties)?.state == .unknown)
        properties["Percentage"] = .uint32(62)
        #expect(BatteryReading(properties: properties) == nil, "of another type")
        #expect(BatteryReading(properties: [:]) == nil)
        #expect(
            BatteryReading(properties: ["IsPresent": .boolean(false)])
                == BatteryReading(isPresent: false))
    }

    // MARK: - Against the bus

    /// Drive the service as the shell's loop does until its read is done, with
    /// `upower` answering where the test has one.
    private func finishReading(
        _ service: UPowerService, from upower: FakeUPower? = nil
    ) throws {
        for _ in 0..<100 where service.isReading {
            _ = try upower?.connection.process()
            _ = try service.dispatch()
            guard service.isReading else { return }
            var interest = [
                pollfd(fd: service.fileDescriptor, events: service.pollEvents, revents: 0)
            ]
            if let connection = upower?.connection {
                interest.append(
                    pollfd(
                        fd: connection.fileDescriptor, events: connection.pollEvents, revents: 0))
            }
            _ = unsafe poll(&interest, nfds_t(interest.count), 50)
        }
        #expect(!service.isReading, "UPower did not answer")
    }

    @Test func startingReadsTheDisplayDevice() throws {
        let upower = try FakeUPower(on: bus, battery: Self.discharging)
        let service = UPowerService(connection: try bus.connect(as: .system))

        var changes: [BatteryReading] = []
        service.onChange = { changes.append($0) }
        try service.start()
        #expect(changes.isEmpty, "starting waits for no reply")
        try finishReading(service, from: upower)

        #expect(changes == [Self.discharging], "the first reading is always reported")
        #expect(service.reading == Self.discharging)
        #expect(service.isAvailable)
    }

    /// An absent service is a configuration, not an error. A machine with no
    /// UPower must not make `start()` throw, or every caller has to special-case
    /// the most ordinary failure there is.
    @Test func anAbsentServiceDoesNotThrow() throws {
        let service = UPowerService(connection: try bus.connect(as: .system))
        var changes: [BatteryReading] = []
        service.onChange = { changes.append($0) }
        try service.start()
        try finishReading(service)

        // The widget-facing state says absent rather than broken.
        #expect(!service.isAvailable)
        #expect(changes == [BatteryReading(isPresent: false)])
        #expect(service.reading == BatteryReading(isPresent: false))
    }

    /// A repeated identical reading does not re-notify. A bar widget redraws on
    /// every change, and UPower emits PropertiesChanged for values a widget does
    /// not display.
    @Test func anUnchangedReadingDoesNotNotifyAgain() throws {
        let upower = try FakeUPower(on: bus, battery: Self.discharging)
        let service = UPowerService(connection: try bus.connect(as: .system))

        var changes: [BatteryReading] = []
        service.onChange = { changes.append($0) }
        try service.start()
        try finishReading(service, from: upower)

        service.refresh()
        service.refresh()
        try finishReading(service, from: upower)
        #expect(upower.reads == 3, "each refresh read the battery again")
        #expect(changes == [Self.discharging], "identical readings are not changes")

        var drained = Self.discharging
        drained.percentage = 62
        upower.battery = drained
        service.refresh()
        try finishReading(service, from: upower)
        #expect(changes == [Self.discharging, drained])
    }
}
