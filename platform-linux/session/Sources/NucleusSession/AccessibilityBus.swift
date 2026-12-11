import Glibc
import NucleusDiagnostics
import NucleusLinuxDBus
import NucleusLinuxReactor

/// The session's accessibility bus: the AT-SPI bus its applications and
/// assistive technologies share, which `nucleus session` runs beside its
/// private session bus and exports as `AT_SPI_BUS_ADDRESS`.
///
/// The session owns it, as it owns the session bus, so the AT-SPI registry
/// the bus activates runs in the session, with its environment. It also owns
/// `org.a11y.Bus` on the session bus, answering where the bus is and whether
/// accessibility is on, which keeps the session bus from activating
/// `at-spi-bus-launcher`: that launcher prefers dbus-broker, which activates
/// services only through the user's systemd manager, outside the session.
@MainActor
final class AccessibilityBus {
    static let token: UInt64 = 1 << 57
    static let exitToken: UInt64 = 1 << 56
    private static let name = "org.a11y.Bus"
    private static let path = "/org/a11y/bus"
    private static let statusInterface = "org.a11y.Status"
    /// AT-SPI's own configuration for its bus: the machine's, then the
    /// package's.
    private static let configurations = [
        "/etc/at-spi2/accessibility.conf", "/usr/share/defaults/at-spi2/accessibility.conf",
    ]

    let daemon: BusDaemon
    private let connection: SDBusConnection
    private var registration: SDBusObjectRegistration?
    /// `org.a11y.Status`: toolkits expose their accessibility trees when
    /// either is on, and a screen reader turns `screenReaderEnabled` on.
    private var isEnabled = false
    private var screenReaderEnabled = false
    private var daemonExited = false
    /// Whether the session bus connection failed and is no longer polled.
    private var connectionLost = false

    /// Start the accessibility bus in `cgroup`, export its address to the
    /// session, and take `org.a11y.Bus` on `sessionBus`.
    init(runtimeDirectory: String, cgroup: Int32, sessionBus: String) throws {
        guard
            let configuration = Self.configurations.first(where: {
                unsafe access($0, R_OK) == 0
            })
        else {
            throw BusDaemonFailure(
                "no AT-SPI bus configuration: \(Self.configurations.joined(separator: " or ")) is missing"
            )
        }
        let socket = "\(runtimeDirectory)/at-spi-bus"
        // The registry the bus activates finds the bus through the
        // environment it inherits, as every client in the session does.
        guard unsafe setenv("AT_SPI_BUS_ADDRESS", "unix:path=\(socket)", 1) == 0 else {
            throw BusDaemonFailure("exporting the accessibility bus address failed: errno \(errno)")
        }
        daemon = try BusDaemon(socket: socket, cgroup: cgroup, configFile: configuration)
        do {
            connection = try SDBusConnection(address: sessionBus)
        } catch {
            daemon.terminate()
            throw BusDaemonFailure("connecting to the session bus failed: \(error)")
        }
        do {
            try own()
        } catch {
            connection.close()
            daemon.terminate()
            throw error
        }
    }

    private func own() throws {
        // DO_NOT_QUEUE: the session's bus has no other owner, so anything but
        // primary ownership is a fault.
        let reply = try connection.call(
            service: "org.freedesktop.DBus", path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus", member: "RequestName",
            encode: { writer in
                writer.string(Self.name)
                return writer.uint32(4)
            },
            decode: { $0.readUInt32() })
        guard reply == 1 else {
            throw BusDaemonFailure("taking \(Self.name) on the session bus failed: reply \(reply)")
        }
        registration = try connection.registerFallback(path: Self.path) { [weak self] message in
            self?.handle(message) ?? 0
        }
    }

    /// The session bus connection's descriptor to poll, what is already
    /// queued processed first, and the daemon's exit while it runs.
    func interests() -> [LinuxReactorInterest] {
        drain()
        var interests: [LinuxReactorInterest] = []
        if !connectionLost {
            interests.append(
                LinuxReactorInterest(
                    token: Self.token, fileDescriptor: connection.fileDescriptor,
                    events: connection.pollEvents))
        }
        if !daemonExited {
            interests.append(
                LinuxReactorInterest(
                    token: Self.exitToken, fileDescriptor: daemon.exitDescriptor,
                    events: Int16(POLLIN)))
        }
        return interests
    }

    /// When the connection's next timeout falls.
    var wakeAfterNanoseconds: UInt64? {
        connectionLost ? nil : connection.timeoutMicroseconds().map { $0 * 1_000 }
    }

    /// Process what the session bus sent; whether `event` was the
    /// connection's.
    @discardableResult
    func handle(_ event: LinuxReactorEvent) -> Bool {
        switch event.token {
        case Self.token:
            drain()
        case Self.exitToken:
            // Applications lose their accessibility trees, not their session.
            if daemon.reap() {
                daemonExited = true
                NucleusLogger(subsystem: "session").error("the accessibility bus exited")
            }
        default:
            return false
        }
        return true
    }

    /// Process everything queued on the connection.
    func drain() {
        guard !connectionLost else { return }
        do {
            while try connection.process() {}
        } catch {
            // The session bus went away, which ends the session on its own;
            // the connection is no longer polled.
            connectionLost = true
            registration = nil
            connection.close(flush: false)
            NucleusLogger(subsystem: "session").warning(
                "the accessibility bus's session connection failed: \(error)")
        }
    }

    /// Release the name and stop the bus.
    func terminate() {
        registration = nil
        connection.close()
        daemon.terminate()
    }

    private func handle(_ message: borrowing SDBusMessage) -> Int32 {
        guard message.path == Self.path else { return 0 }
        switch (message.interface, message.member) {
        case ("org.a11y.Bus", "GetAddress"):
            return message.reply { $0.string("unix:path=\(self.socketPath)") }
        case ("org.freedesktop.DBus.Properties", "Get"):
            guard let interface = message.readString(), let property = message.readString(),
                interface == Self.statusInterface, let value = status(property)
            else { return unknownProperty(message) }
            return message.reply { writer in writer.variant(signature: "b") { $0.boolean(value) } }
        case ("org.freedesktop.DBus.Properties", "GetAll"):
            guard let interface = message.readString(), interface == Self.statusInterface else {
                return message.reply {
                    $0.container(type: Self.array, signature: "{sv}") { _ in 0 }
                }
            }
            return message.reply { writer in
                self.statusDictionary(&writer)
            }
        case ("org.freedesktop.DBus.Properties", "Set"):
            guard let interface = message.readString(), let property = message.readString(),
                interface == Self.statusInterface, status(property) != nil,
                let value = message.readVariantBoolean()
            else { return unknownProperty(message) }
            set(property, to: value)
            return message.reply()
        case ("org.freedesktop.DBus.Introspectable", "Introspect"):
            return message.reply { $0.string(Self.introspection) }
        default:
            return 0
        }
    }

    private var socketPath: String {
        String(daemon.address.dropFirst("unix:path=".count))
    }

    private func status(_ property: String) -> Bool? {
        switch property {
        case "IsEnabled": isEnabled
        case "ScreenReaderEnabled": screenReaderEnabled
        default: nil
        }
    }

    private func set(_ property: String, to value: Bool) {
        guard status(property) != value else { return }
        if property == "IsEnabled" { isEnabled = value } else { screenReaderEnabled = value }
        connection.emitSignal(
            path: Self.path, interface: "org.freedesktop.DBus.Properties",
            member: "PropertiesChanged"
        ) { writer in
            writer.string(Self.statusInterface)
            writer.container(type: Self.array, signature: "{sv}") { writer in
                writer.container(type: Self.dictionaryEntry, signature: "sv") {
                    $0.string(property)
                    return $0.variant(signature: "b") { $0.boolean(value) }
                }
            }
            return writer.stringArray([])
        }
    }

    private func statusDictionary(_ writer: inout SDBusMessageWriter) -> Int32 {
        writer.container(type: Self.array, signature: "{sv}") { writer in
            for (name, value) in [
                ("IsEnabled", isEnabled), ("ScreenReaderEnabled", screenReaderEnabled),
            ] {
                let result = writer.container(type: Self.dictionaryEntry, signature: "sv") {
                    $0.string(name)
                    return $0.variant(signature: "b") { $0.boolean(value) }
                }
                guard result >= 0 else { return result }
            }
            return 0
        }
    }

    private func unknownProperty(_ message: borrowing SDBusMessage) -> Int32 {
        message.replyError(
            name: "org.freedesktop.DBus.Error.UnknownProperty",
            message: "\(Self.statusInterface) has IsEnabled and ScreenReaderEnabled")
    }

    private static let array = CChar(UInt8(ascii: "a"))
    private static let dictionaryEntry = CChar(UInt8(ascii: "e"))

    private static let introspection = """
        <!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
         "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
        <node>
          <interface name="org.a11y.Bus">
            <method name="GetAddress"><arg type="s" name="address" direction="out"/></method>
          </interface>
          <interface name="org.a11y.Status">
            <property name="IsEnabled" type="b" access="readwrite"/>
            <property name="ScreenReaderEnabled" type="b" access="readwrite"/>
          </interface>
          <interface name="org.freedesktop.DBus.Properties">
            <method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
            <method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method>
            <method name="Set"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/></method>
            <signal name="PropertiesChanged"><arg type="s"/><arg type="a{sv}"/><arg type="as"/></signal>
          </interface>
          <interface name="org.freedesktop.DBus.Introspectable">
            <method name="Introspect"><arg type="s" direction="out"/></method>
          </interface>
        </node>
        """
}
