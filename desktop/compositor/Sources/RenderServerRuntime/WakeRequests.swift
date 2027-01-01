import LinuxDBus
import BitmeadowDiagnostics

/// The applications that asked for the display to stay on, each until it
/// takes its request back or leaves the bus.
struct WakeRequestLedger {
    private var requesters: [UInt32: String] = [:]
    private var lastCookie: UInt32 = 0

    var isEmpty: Bool { requesters.isEmpty }

    /// Hold a request of the bus client `requester`. The cookie it is taken
    /// back by is never zero, which some applications read as a failure.
    mutating func hold(for requester: String) -> UInt32 {
        repeat {
            lastCookie &+= 1
        } while lastCookie == 0 || requesters[lastCookie] != nil
        requesters[lastCookie] = requester
        return lastCookie
    }

    /// End the request `cookie`, if it is `requester`'s own.
    mutating func release(_ cookie: UInt32, by requester: String) {
        if requesters[cookie] == requester { requesters[cookie] = nil }
    }

    mutating func releaseAll(of requester: String) {
        requesters = requesters.filter { $0.value != requester }
    }
}

/// `org.freedesktop.ScreenSaver` on the session bus, where an application
/// asks for the display to stay on when it has no Wayland surface to say so
/// with, as X clients have none.
///
/// The compositor answers because it keeps the idle clock and lives as long
/// as the applications do. A request holds whatever its application shows,
/// which the bus does not say.
@MainActor
final class WakeRequests {
    private static let name = "org.freedesktop.ScreenSaver"
    /// Applications disagree about where the object is.
    private static let paths = ["/org/freedesktop/ScreenSaver", "/ScreenSaver"]
    private static let bus = "org.freedesktop.DBus"

    private let connection: SDBusConnection
    private var registrations: [SDBusObjectRegistration] = []
    private var ledger = WakeRequestLedger()

    var isHoldingDisplayOn: Bool { !ledger.isEmpty }
    var fileDescriptor: Int32 { connection.fileDescriptor }
    var pollEvents: Int16 { connection.pollEvents }
    func timeoutMicroseconds() -> UInt64? { connection.timeoutMicroseconds() }

    /// Queue taking the name on the bus at `address`, waiting for nothing.
    init(address: String) throws(DBusError) {
        connection = try SDBusConnection(address: address)
        for path in Self.paths {
            registrations.append(
                try connection.registerFallback(path: path) { [weak self] message in
                    self?.handle(message) ?? 0
                })
        }
        // Departures are heard before the first request can come.
        try call("AddMatch") {
            $0.string(
                "type='signal',sender='\(Self.bus)',interface='\(Self.bus)',"
                    + "member='NameOwnerChanged',arg2=''")
        }
        // DO_NOT_QUEUE: the session's bus has no other owner.
        try call("RequestName") { writer in
            writer.string(Self.name)
            return writer.uint32(4)
        }
    }

    /// Serve what the bus sent. A bus that failed holds nothing any more.
    func process() throws(DBusError) {
        try connection.process { [weak self] message in
            guard let self, message.interface == Self.bus,
                message.member == "NameOwnerChanged", let client = message.readString()
            else { return }
            ledger.releaseAll(of: client)
        }
    }

    private func call(
        _ member: String, encode: (inout SDBusMessageWriter) -> Int32
    ) throws(DBusError) {
        try connection.callAsync(
            service: Self.bus, path: "/org/freedesktop/DBus", interface: Self.bus,
            member: member, encode: encode
        ) { result in
            switch result {
            case .success(let reply):
                guard member == "RequestName", let answer = reply.readUInt32(), answer != 1
                else { return }
                Self.report("\(Self.name) is taken on the session bus: reply \(answer)")
            case .failure(let error):
                Self.report("\(member) failed: \(error)")
            }
        }
    }

    private func handle(_ message: borrowing SDBusMessage) -> Int32 {
        switch (message.interface, message.member) {
        case (Self.name, "Inhibit"):
            let cookie = ledger.hold(for: message.sender)
            return message.reply { $0.uint32(cookie) }
        case (Self.name, "UnInhibit"):
            guard let cookie = message.readUInt32() else { return invalidArguments(message) }
            ledger.release(cookie, by: message.sender)
            return message.reply()
        case ("org.freedesktop.DBus.Introspectable", "Introspect"):
            return message.reply { $0.string(Self.introspection) }
        default:
            return 0
        }
    }

    private func invalidArguments(_ message: borrowing SDBusMessage) -> Int32 {
        message.replyError(
            name: "org.freedesktop.DBus.Error.InvalidArgs",
            message: "\(message.member) does not take '\(message.signature)'")
    }

    private static func report(_ problem: String) {
        BitmeadowLogger(subsystem: "wake-requests").error("\(problem)")
    }

    private static let introspection = """
        <!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
          "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
        <node>
          <interface name="org.freedesktop.ScreenSaver">
            <method name="Inhibit">
              <arg name="application_name" type="s" direction="in"/>
              <arg name="reason_for_inhibit" type="s" direction="in"/>
              <arg name="cookie" type="u" direction="out"/>
            </method>
            <method name="UnInhibit">
              <arg name="cookie" type="u" direction="in"/>
            </method>
          </interface>
        </node>
        """
}
