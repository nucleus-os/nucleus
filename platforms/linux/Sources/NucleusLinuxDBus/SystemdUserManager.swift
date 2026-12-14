#if os(Linux)
import NucleusLinuxDBusC

#if canImport(Glibc)
import Glibc
#endif

private let variantType = CChar(UInt8(ascii: "v"))
private let structType = CChar(UInt8(ascii: "r"))
private let arrayType = CChar(UInt8(ascii: "a"))

/// The user's systemd manager, reached on its private socket, the connection
/// `systemctl --user` prefers.
///
/// The private socket needs no message bus and no inherited bus address, so
/// it works the same from a login, from inside a session, and from a test's
/// sandbox. Every request names processes by pidfd, which stays exact across
/// PID namespaces.
@MainActor
package final class SystemdUserManager {
    private static let service = "org.freedesktop.systemd1"
    private static let managerPath = "/org/freedesktop/systemd1"
    private static let managerInterface = "org.freedesktop.systemd1.Manager"
    private static let unitInterface = "org.freedesktop.systemd1.Unit"
    private static let propertiesInterface = "org.freedesktop.DBus.Properties"

    /// A unit of the manager.
    package struct Unit: Sendable, Equatable {
        /// The unit's name, such as `nucleus-session-2.service`.
        package var name: String
        /// The unit's object path on the manager.
        package var path: String

        /// The interface that carries the unit type's own properties, or nil
        /// for a type that has none the session reads.
        var typeInterface: String? {
            if name.hasSuffix(".service") { return "org.freedesktop.systemd1.Service" }
            if name.hasSuffix(".scope") { return "org.freedesktop.systemd1.Scope" }
            return nil
        }
    }

    /// A service the manager starts on request, which exists until it ends.
    package struct TransientService: Sendable {
        /// What the service is to the session.
        package enum Role: Sendable {
            /// A session: its cgroup is delegated to it, and its main process
            /// has its chance to stop the rest before the manager kills them.
            /// A session that fails stays loaded, so its exit can be read,
            /// until `resetFailed`.
            case session
            /// An application, which runs until its last process ends, stops
            /// with `partOf`, the unit that contains its session, and is
            /// collected once it ends.
            case application(partOf: String)
        }

        /// Where the service's standard output and error go.
        package enum Output: Sendable {
            /// Descriptors, which the manager duplicates.
            case descriptors(output: Int32, error: Int32)
            /// A file, appended to.
            case appending(path: String)
            /// The journal.
            case journal
        }

        /// The unit's name, which must end in `.service`.
        package var name: String
        package var description: String
        package var role: Role
        /// The slice the unit runs in.
        package var slice: String
        /// The executable and its arguments, `arguments[0]` included.
        package var executable: String
        package var arguments: [String]
        /// The unit's whole environment, as `NAME=value` entries.
        package var environment: [String]
        package var workingDirectory: String
        package var output: Output

        package init(
            name: String, description: String, role: Role, slice: String,
            executable: String, arguments: [String], environment: [String],
            workingDirectory: String, output: Output
        ) {
            self.name = name
            self.description = description
            self.role = role
            self.slice = slice
            self.executable = executable
            self.arguments = arguments
            self.environment = environment
            self.workingDirectory = workingDirectory
            self.output = output
        }
    }

    /// How a service's main process ended.
    package struct ServiceExit: Sendable, Equatable {
        /// The `si_code` of its exit: `CLD_EXITED`, `CLD_KILLED`, or
        /// `CLD_DUMPED`, or 0 when it never ran.
        package var code: Int32
        /// Its exit status, or the signal that ended it.
        package var status: Int32

        /// The status a shell reports for it: its exit status, 128 plus the
        /// signal that ended it, or 1 when it never ran.
        package var shellStatus: Int32 {
            switch Int(code) {
            case Int(CLD_EXITED): status
            case Int(CLD_KILLED), Int(CLD_DUMPED): 128 + status
            default: 1
            }
        }
    }

    private let connection: SDBusConnection

    /// Connect to the manager of the user running this process, whose
    /// runtime directory logind keeps at `/run/user/<uid>`. A session points
    /// `XDG_RUNTIME_DIR` at a directory of its own, so the manager is never
    /// found through it.
    package init() throws(DBusError) {
        connection = try SDBusConnection(
            address: "unix:path=/run/user/\(getuid())/systemd/private", busClient: false)
    }

    isolated deinit { connection.close(flush: false) }

    /// The descriptor to poll before calling `process()`.
    package var fileDescriptor: Int32 { connection.fileDescriptor }
    /// The events to poll `fileDescriptor` for.
    package var pollEvents: Int16 { connection.pollEvents }

    /// Read and dispatch what the manager sent; whether anything arrived.
    @discardableResult
    package func process(
        jobRemoved:
            @escaping @MainActor (_ path: String, _ unit: String, _ result: String) -> Void = {
                _, _, _ in
            }
    ) throws(DBusError) -> Bool {
        try connection.process { message in
            guard message.path == Self.managerPath, message.interface == Self.managerInterface,
                message.member == "JobRemoved", message.signature == "uoss",
                message.readUInt32() != nil, let path = message.readObjectPath(),
                let name = message.readString(), let result = message.readString()
            else { return }
            jobRemoved(path, name, result)
        }
    }

    /// The unit `processDescriptor`, a pidfd, belongs to.
    package func unit(ofProcess processDescriptor: Int32) throws(DBusError) -> Unit {
        try connection.call(
            service: Self.service, path: Self.managerPath,
            interface: Self.managerInterface, member: "GetUnitByPIDFD",
            encode: { $0.fileDescriptor(processDescriptor) },
            decode: { reply in
                guard let path = reply.readObjectPath(),
                    let name = reply.readString()
                else { return nil }
                return Unit(name: name, path: path)
            })
    }

    /// The loaded unit named `name`.
    package func unit(named name: String) throws(DBusError) -> Unit {
        let path = try connection.call(
            service: Self.service, path: Self.managerPath,
            interface: Self.managerInterface, member: "GetUnit",
            encode: { $0.string(name) },
            decode: { $0.readObjectPath() })
        return Unit(name: name, path: path)
    }

    /// Whether the manager delegated `unit`'s cgroup to the unit's processes.
    package func isDelegated(_ unit: Unit) throws(DBusError) -> Bool {
        guard let interface = unit.typeInterface else { return false }
        return try property(of: unit, interface: interface, "Delegate") {
            $0.readVariantBoolean()
        }
    }

    /// The unit's active state: `active`, `inactive`, `failed`, and the
    /// states between them.
    package func activeState(of unit: Unit) throws(DBusError) -> String {
        try property(of: unit, interface: Self.unitInterface, "ActiveState") {
            $0.readVariantString()
        }
    }

    /// Whether a job for `unit` is queued or running.
    package func hasPendingJob(_ unit: Unit) throws(DBusError) -> Bool {
        try property(of: unit, interface: Self.unitInterface, "Job") { reply in
            guard reply.enterContainer(type: variantType, signature: "(uo)"),
                reply.enterContainer(type: structType, signature: "uo"),
                let identifier = reply.readUInt32()
            else { return nil }
            return identifier != 0
        }
    }

    /// The service's main process, running or ended, or 0 when it never
    /// started one.
    package func mainProcessID(of unit: Unit) throws(DBusError) -> Int32 {
        try property(of: unit, interface: "org.freedesktop.systemd1.Service", "ExecMainPID") {
            $0.readVariantUInt32().map { Int32(bitPattern: $0) }
        }
    }

    /// How the service's main process ended.
    package func exit(of unit: Unit) throws(DBusError) -> ServiceExit {
        let interface = "org.freedesktop.systemd1.Service"
        let code = try property(of: unit, interface: interface, "ExecMainCode") {
            $0.readVariantInt32()
        }
        let status = try property(of: unit, interface: interface, "ExecMainStatus") {
            $0.readVariantInt32()
        }
        return ServiceExit(code: code, status: status)
    }

    /// Ask the manager to send this connection its unit and job signals,
    /// which wake a caller polling `fileDescriptor`.
    package func subscribe() throws(DBusError) {
        _ = try connection.call(
            service: Self.service, path: Self.managerPath,
            interface: Self.managerInterface, member: "Subscribe",
            decode: { _ in () })
    }

    /// Return the start job path. The unit may already be collected
    /// before a subsequent GetUnit call reaches the manager.
    package func start(_ service: TransientService) throws(DBusError) -> String {
        try connection.call(
            service: Self.service, path: Self.managerPath,
            interface: Self.managerInterface, member: "StartTransientUnit",
            encode: { writer in
                writer.string(service.name)
                writer.string("fail")
                writer.container(type: arrayType, signature: "(sv)") { properties in
                    Self.property(&properties, "Description", "s") {
                        $0.string(service.description)
                    }
                    Self.property(&properties, "Slice", "s") { $0.string(service.slice) }
                    Self.property(&properties, "Type", "s") { $0.string("exec") }
                    Self.property(&properties, "ExecStart", "a(sasb)") { value in
                        value.container(type: arrayType, signature: "(sasb)") { commands in
                            commands.structValue(signature: "sasb") { command in
                                command.string(service.executable)
                                command.stringArray(service.arguments)
                                return command.boolean(false)
                            }
                        }
                    }
                    Self.property(&properties, "Environment", "as") {
                        $0.stringArray(service.environment)
                    }
                    Self.property(&properties, "WorkingDirectory", "s") {
                        $0.string(service.workingDirectory)
                    }
                    switch service.output {
                    case .descriptors(let output, let error):
                        Self.property(&properties, "StandardOutputFileDescriptor", "h") {
                            $0.fileDescriptor(output)
                        }
                        Self.property(&properties, "StandardErrorFileDescriptor", "h") {
                            $0.fileDescriptor(error)
                        }
                    case .appending(let path):
                        Self.property(&properties, "StandardOutputFileToAppend", "s") {
                            $0.string(path)
                        }
                        Self.property(&properties, "StandardErrorFileToAppend", "s") {
                            $0.string(path)
                        }
                    case .journal:
                        Self.property(&properties, "StandardOutput", "s") { $0.string("journal") }
                        Self.property(&properties, "StandardError", "s") { $0.string("journal") }
                    }
                    switch service.role {
                    case .session:
                        Self.property(&properties, "Delegate", "b") { $0.boolean(true) }
                        return Self.property(&properties, "KillMode", "s") { $0.string("mixed") }
                    case .application(let session):
                        Self.property(&properties, "CollectMode", "s") {
                            $0.string("inactive-or-failed")
                        }
                        // A launcher that forks the application and exits
                        // leaves it running in the unit.
                        Self.property(&properties, "ExitType", "s") { $0.string("cgroup") }
                        Self.property(&properties, "PartOf", "as") { $0.stringArray([session]) }
                        return Self.property(&properties, "After", "as") {
                            $0.stringArray([session])
                        }
                    }
                }
                return writer.container(type: arrayType, signature: "(sa(sv))") { _ in 0 }
            },
            decode: { $0.readObjectPath() })
    }

    /// Ask the manager to stop the named unit, replacing any job it has.
    package func stop(_ name: String) throws(DBusError) {
        _ = try connection.call(
            service: Self.service, path: Self.managerPath,
            interface: Self.managerInterface, member: "StopUnit",
            encode: {
                $0.string(name)
                return $0.string("replace")
            },
            decode: { $0.readObjectPath() })
    }

    /// Forget that the unit named `name` failed, so the manager collects it.
    package func resetFailed(_ name: String) throws(DBusError) {
        _ = try connection.call(
            service: Self.service, path: Self.managerPath,
            interface: Self.managerInterface, member: "ResetFailedUnit",
            encode: { $0.string(name) },
            decode: { _ in () })
    }

    private func property<Value>(
        of unit: Unit, interface: String, _ name: String,
        decode: (borrowing SDBusMessage) -> Value?
    ) throws(DBusError) -> Value {
        try connection.call(
            service: Self.service, path: unit.path,
            interface: Self.propertiesInterface, member: "Get",
            encode: {
                $0.string(interface)
                return $0.string(name)
            },
            decode: decode)
    }

    @discardableResult
    private static func property(
        _ writer: inout SDBusMessageWriter, _ name: String, _ signature: String,
        _ value: (inout SDBusMessageWriter) -> Int32
    ) -> Int32 {
        writer.structValue(signature: "sv") { entry in
            entry.string(name)
            return entry.variant(signature: signature, value)
        }
    }
}
extension DBusError {
    /// Whether the error says the unit asked about is no longer loaded: the
    /// manager collected it.
    package var unitIsGone: Bool {
        name == "org.freedesktop.systemd1.NoSuchUnit"
            || name == "org.freedesktop.DBus.Error.UnknownObject"
    }
}
#endif
