#if os(Linux)
import LinuxDBusC

#if canImport(Glibc)
import Glibc
#endif

private let dbusTypeArray = CChar(UInt8(ascii: "a"))
private let dbusTypeBoolean = CChar(UInt8(ascii: "b"))
private let dbusTypeDouble = CChar(UInt8(ascii: "d"))
private let dbusTypeInt16 = CChar(UInt8(ascii: "n"))
private let dbusTypeInt32 = CChar(UInt8(ascii: "i"))
private let dbusTypeInt64 = CChar(UInt8(ascii: "x"))
private let dbusTypeObjectPath = CChar(UInt8(ascii: "o"))
private let dbusTypeString = CChar(UInt8(ascii: "s"))
private let dbusTypeUInt64 = CChar(UInt8(ascii: "t"))
private let dbusTypeUnixFD = CChar(UInt8(ascii: "h"))
private let dbusTypeStruct = CChar(UInt8(ascii: "r"))
private let dbusTypeUInt32 = CChar(UInt8(ascii: "u"))
private let dbusTypeVariant = CChar(UInt8(ascii: "v"))

private func dbusObjectHandler(
    _ rawMessage: OpaquePointer?,
    _ userData: UnsafeMutableRawPointer?,
    _ error: UnsafeMutablePointer<sd_bus_error>?
) -> Int32 {
    guard let rawMessage = unsafe rawMessage,
        let userData = unsafe userData
    else { return -EINVAL }
    let registration = unsafe Unmanaged<SDBusObjectRegistration>
        .fromOpaque(userData)
        .takeUnretainedValue()
    let address = UInt(bitPattern: rawMessage)
    return MainActor.assumeIsolated {
        guard registration.isActive,
            let message = unsafe OpaquePointer(bitPattern: address)
        else { return -ECANCELED }
        return registration.handler(unsafe SDBusMessage(message))
    }
}

private func dbusPendingCallHandler(
    _ rawMessage: OpaquePointer?,
    _ userData: UnsafeMutableRawPointer?,
    _ error: UnsafeMutablePointer<sd_bus_error>?
) -> Int32 {
    guard let userData = unsafe userData else { return -EINVAL }
    let pending = unsafe Unmanaged<SDBusPendingCall>
        .fromOpaque(userData)
        .takeUnretainedValue()
    let address = unsafe rawMessage.map { UInt(bitPattern: $0) }
    return MainActor.assumeIsolated {
        guard let handler = pending.takeHandler() else { return 0 }
        guard let address,
            let rawMessage = unsafe OpaquePointer(bitPattern: address)
        else {
            handler(
                .failure(
                    DBusError(
                        name: "cloud.bitmeadow.DBus.Error.InvalidReply",
                        message: "The asynchronous D-Bus call returned no reply")))
            return 1
        }
        let message = unsafe SDBusMessage(rawMessage)
        if let failure = message.methodError {
            handler(.failure(failure))
        } else {
            handler(.success(message))
        }
        return 1
    }
}

/// A borrowed message valid only for the duration of an sd-bus callback.
///
/// Callers decode it synchronously. The raw pointer never leaves this module,
/// which keeps message lifetime and Swift/C callback assumptions in one place.
@safe package struct SDBusMessage {
    fileprivate let raw: OpaquePointer

    fileprivate init(_ raw: OpaquePointer) {
        unsafe self.raw = raw
    }

    package var path: String {
        unsafe Self.string(sd_bus_message_get_path(raw))
    }

    package var interface: String {
        unsafe Self.string(sd_bus_message_get_interface(raw))
    }

    package var member: String {
        unsafe Self.string(sd_bus_message_get_member(raw))
    }

    /// The unique name of the bus client that sent it.
    package var sender: String {
        unsafe Self.string(sd_bus_message_get_sender(raw))
    }

    package var signature: String {
        unsafe Self.string(sd_bus_message_get_signature(raw, 1))
    }

    package var methodError: DBusError? {
        guard unsafe bitmeadow_dbus_message_is_error(raw) != 0 else {
            return nil
        }
        let name = unsafe String(
            cString: bitmeadow_dbus_message_error_name(raw))
        let message = unsafe String(
            cString: bitmeadow_dbus_message_error_message(raw))
        return DBusError(name: name, message: message)
    }

    package func readString() -> String? {
        var value: UnsafePointer<CChar>?
        guard
            unsafe sd_bus_message_read_basic(
                raw, dbusTypeString, &value) > 0,
            let value = unsafe value
        else { return nil }
        return unsafe String(cString: value)
    }

    package func readObjectPath() -> String? {
        var value: UnsafePointer<CChar>?
        guard
            unsafe sd_bus_message_read_basic(
                raw, dbusTypeObjectPath, &value) > 0,
            let value = unsafe value
        else { return nil }
        return unsafe String(cString: value)
    }

    package func readInt32() -> Int32? {
        var value: Int32 = 0
        guard
            unsafe sd_bus_message_read_basic(
                raw, dbusTypeInt32, &value) > 0
        else { return nil }
        return value
    }

    package func readUInt32() -> UInt32? {
        var value: UInt32 = 0
        guard
            unsafe sd_bus_message_read_basic(
                raw, dbusTypeUInt32, &value) > 0
        else { return nil }
        return value
    }

    package func readBoolean() -> Bool? {
        var value: Int32 = 0
        guard
            unsafe sd_bus_message_read_basic(
                raw, dbusTypeBoolean, &value) > 0
        else { return nil }
        return value != 0
    }

    package func readDouble() -> Double? {
        var value = 0.0
        guard
            unsafe sd_bus_message_read_basic(
                raw, dbusTypeDouble, &value) > 0
        else { return nil }
        return value
    }

    package func readVariantUInt32() -> UInt32? {
        guard enterContainer(type: dbusTypeVariant, signature: "u") else {
            return nil
        }
        guard let value = readUInt32(), exitContainer() else { return nil }
        return value
    }

    package func readVariantBoolean() -> Bool? {
        guard enterContainer(type: dbusTypeVariant, signature: "b") else {
            return nil
        }
        guard let value = readBoolean(), exitContainer() else { return nil }
        return value
    }

    package func readVariantString() -> String? {
        guard enterContainer(type: dbusTypeVariant, signature: "s") else {
            return nil
        }
        guard let value = readString(), exitContainer() else { return nil }
        return value
    }

    package func readVariantInt32() -> Int32? {
        guard enterContainer(type: dbusTypeVariant, signature: "i") else {
            return nil
        }
        guard let value = readInt32(), exitContainer() else { return nil }
        return value
    }

    package func readVariantDouble() -> Double? {
        guard enterContainer(type: dbusTypeVariant, signature: "d") else {
            return nil
        }
        guard let value = readDouble(), exitContainer() else { return nil }
        return value
    }

    /// Read the `a{sv}` a `Properties.GetAll` replies with, leaving out values
    /// that are not of a type `DBusPropertyValue` carries. `nil` for a body of
    /// another shape.
    func readProperties() -> [String: DBusPropertyValue]? {
        let dictionaryEntry = CChar(UInt8(ascii: "e"))
        guard signature == "a{sv}",
            enterContainer(type: dbusTypeArray, signature: "{sv}")
        else { return nil }
        var properties: [String: DBusPropertyValue] = [:]
        while enterContainer(type: dictionaryEntry, signature: "sv") {
            guard let name = readString() else { return nil }
            var type: CChar = 0
            var contents: UnsafePointer<CChar>?
            guard unsafe sd_bus_message_peek_type(raw, &type, &contents) > 0 else { return nil }
            switch unsafe Self.string(contents) {
            case "b":
                guard let value = readVariantBoolean() else { return nil }
                properties[name] = .boolean(value)
            case "u":
                guard let value = readVariantUInt32() else { return nil }
                properties[name] = .uint32(value)
            case "x":
                guard let value = readVariantInt64() else { return nil }
                properties[name] = .int64(value)
            case "d":
                guard let value = readVariantDouble() else { return nil }
                properties[name] = .double(value)
            default:
                guard skip(signature: "v") else { return nil }
            }
            guard exitContainer() else { return nil }
        }
        // Leaving fails if a malformed entry ended the loop early.
        return exitContainer() ? properties : nil
    }

    private func readVariantInt64() -> Int64? {
        guard enterContainer(type: dbusTypeVariant, signature: "x") else {
            return nil
        }
        var value: Int64 = 0
        guard unsafe sd_bus_message_read_basic(raw, dbusTypeInt64, &value) > 0,
            exitContainer()
        else { return nil }
        return value
    }

    package func enterContainer(type: CChar, signature: String) -> Bool {
        signature.withCString {
            unsafe sd_bus_message_enter_container(raw, type, $0) > 0
        }
    }

    package func exitContainer() -> Bool {
        unsafe sd_bus_message_exit_container(raw) > 0
    }

    package func skip(signature: String) -> Bool {
        signature.withCString {
            unsafe sd_bus_message_skip(raw, $0) >= 0
        }
    }

    package func reply(
        _ body: (inout SDBusMessageWriter) -> Int32 = { _ in 0 }
    ) -> Int32 {
        var reply: OpaquePointer?
        let created = unsafe sd_bus_message_new_method_return(raw, &reply)
        guard created >= 0, let reply = unsafe reply else {
            return created < 0 ? created : -EIO
        }
        defer { unsafe sd_bus_message_unref(reply) }
        var writer = unsafe SDBusMessageWriter(reply)
        let encoded = body(&writer)
        guard encoded >= 0 else { return encoded }
        return unsafe sd_bus_send(nil, reply, nil)
    }

    package func replyError(name: String, message: String) -> Int32 {
        name.withCString { namePointer in
            message.withCString { messagePointer in
                unsafe bitmeadow_dbus_reply_error(
                    raw, namePointer, messagePointer)
            }
        }
    }

    private static func string(
        _ pointer: UnsafePointer<CChar>?
    ) -> String {
        unsafe pointer.map(String.init(cString:)) ?? ""
    }
}

@safe package struct SDBusMessageWriter {
    fileprivate let raw: OpaquePointer
    package private(set) var result: Int32 = 0

    fileprivate init(_ raw: OpaquePointer) {
        unsafe self.raw = raw
    }

    @discardableResult
    package mutating func string(_ value: String) -> Int32 {
        guard result >= 0 else { return result }
        result = value.withCString {
            unsafe sd_bus_message_append_basic(raw, dbusTypeString, $0)
        }
        return result
    }

    @discardableResult
    package mutating func objectPath(_ value: String) -> Int32 {
        guard result >= 0 else { return result }
        result = value.withCString {
            unsafe sd_bus_message_append_basic(
                raw, dbusTypeObjectPath, $0)
        }
        return result
    }

    @discardableResult
    package mutating func int16(_ value: Int16) -> Int32 {
        guard result >= 0 else { return result }
        var value = value
        result = withUnsafePointer(to: &value) {
            unsafe sd_bus_message_append_basic(raw, dbusTypeInt16, $0)
        }
        return result
    }

    @discardableResult
    package mutating func int32(_ value: Int32) -> Int32 {
        guard result >= 0 else { return result }
        var value = value
        result = withUnsafePointer(to: &value) {
            unsafe sd_bus_message_append_basic(raw, dbusTypeInt32, $0)
        }
        return result
    }

    @discardableResult
    package mutating func uint32(_ value: UInt32) -> Int32 {
        guard result >= 0 else { return result }
        var value = value
        result = withUnsafePointer(to: &value) {
            unsafe sd_bus_message_append_basic(raw, dbusTypeUInt32, $0)
        }
        return result
    }

    @discardableResult
    package mutating func boolean(_ value: Bool) -> Int32 {
        guard result >= 0 else { return result }
        var value: Int32 = value ? 1 : 0
        result = withUnsafePointer(to: &value) {
            unsafe sd_bus_message_append_basic(raw, dbusTypeBoolean, $0)
        }
        return result
    }

    @discardableResult
    package mutating func int64(_ value: Int64) -> Int32 {
        guard result >= 0 else { return result }
        var value = value
        result = withUnsafePointer(to: &value) {
            unsafe sd_bus_message_append_basic(raw, dbusTypeInt64, $0)
        }
        return result
    }

    @discardableResult
    package mutating func uint64(_ value: UInt64) -> Int32 {
        guard result >= 0 else { return result }
        var value = value
        result = withUnsafePointer(to: &value) {
            unsafe sd_bus_message_append_basic(raw, dbusTypeUInt64, $0)
        }
        return result
    }

    /// Append a file descriptor, which sd-bus duplicates into the message.
    @discardableResult
    package mutating func fileDescriptor(_ value: Int32) -> Int32 {
        guard result >= 0 else { return result }
        var value = value
        result = withUnsafePointer(to: &value) {
            unsafe sd_bus_message_append_basic(raw, dbusTypeUnixFD, $0)
        }
        return result
    }

    @discardableResult
    package mutating func double(_ value: Double) -> Int32 {
        guard result >= 0 else { return result }
        var value = value
        result = withUnsafePointer(to: &value) {
            unsafe sd_bus_message_append_basic(raw, dbusTypeDouble, $0)
        }
        return result
    }

    @discardableResult
    package mutating func container(
        type: CChar,
        signature: String,
        _ body: (inout SDBusMessageWriter) -> Int32
    ) -> Int32 {
        guard result >= 0 else { return result }
        result = signature.withCString {
            unsafe sd_bus_message_open_container(raw, type, $0)
        }
        guard result >= 0 else { return result }
        let bodyResult = body(&self)
        guard bodyResult >= 0 else {
            result = bodyResult
            return result
        }
        result = unsafe sd_bus_message_close_container(raw)
        return result
    }

    @discardableResult
    package mutating func structValue(
        signature: String,
        _ body: (inout SDBusMessageWriter) -> Int32
    ) -> Int32 {
        container(type: dbusTypeStruct, signature: signature, body)
    }

    @discardableResult
    package mutating func variant(
        signature: String,
        _ body: (inout SDBusMessageWriter) -> Int32
    ) -> Int32 {
        container(type: dbusTypeVariant, signature: signature, body)
    }

    @discardableResult
    package mutating func objectReference(
        busName: String,
        path: String
    ) -> Int32 {
        structValue(signature: "so") { writer in
            let result = writer.string(busName)
            guard result >= 0 else { return result }
            return writer.objectPath(path)
        }
    }

    @discardableResult
    package mutating func objectReferenceArray(
        _ paths: [String],
        busName: String
    ) -> Int32 {
        container(type: dbusTypeArray, signature: "(so)") { writer in
            for path in paths {
                let result = writer.objectReference(
                    busName: busName, path: path)
                guard result >= 0 else { return result }
            }
            return 0
        }
    }

    @discardableResult
    package mutating func stringArray(_ values: [String]) -> Int32 {
        container(type: dbusTypeArray, signature: "s") { writer in
            for value in values {
                let result = writer.string(value)
                guard result >= 0 else { return result }
            }
            return 0
        }
    }

    @discardableResult
    package mutating func uint32Array(_ values: [UInt32]) -> Int32 {
        container(type: dbusTypeArray, signature: "u") { writer in
            for value in values {
                let result = writer.uint32(value)
                guard result >= 0 else { return result }
            }
            return 0
        }
    }

    @discardableResult
    package mutating func stringDictionary(
        _ values: [String: String]
    ) -> Int32 {
        let dictionaryType = CChar(UInt8(ascii: "e"))
        return container(type: dbusTypeArray, signature: "{ss}") { writer in
            for key in values.keys.sorted() {
                let result = writer.container(
                    type: dictionaryType, signature: "ss"
                ) {
                    let result = $0.string(key)
                    guard result >= 0 else { return result }
                    return $0.string(values[key] ?? "")
                }
                guard result >= 0 else { return result }
            }
            return 0
        }
    }

    @discardableResult
    package mutating func stringVariantDictionary(
        _ values: [String: String]
    ) -> Int32 {
        let dictionaryType = CChar(UInt8(ascii: "e"))
        return container(type: dbusTypeArray, signature: "{sv}") { writer in
            for key in values.keys.sorted() {
                let result = writer.container(
                    type: dictionaryType, signature: "sv"
                ) {
                    let result = $0.string(key)
                    guard result >= 0 else { return result }
                    return $0.variant(signature: "s") {
                        $0.string(values[key] ?? "")
                    }
                }
                guard result >= 0 else { return result }
            }
            return 0
        }
    }
}

@MainActor
@safe package final class SDBusObjectRegistration {
    fileprivate var slot: OpaquePointer?
    fileprivate weak var owner: SDBusConnection?
    fileprivate let handler: @MainActor (borrowing SDBusMessage) -> Int32

    fileprivate init(
        handler: @escaping @MainActor (borrowing SDBusMessage) -> Int32
    ) {
        self.handler = handler
    }

    fileprivate var isActive: Bool { unsafe slot != nil }

    package func cancel() {
        guard let slot = unsafe slot else { return }
        unsafe self.slot = nil
        unsafe sd_bus_slot_unref(slot)
        let owner = owner
        self.owner = nil
        owner?.registrationDidCancel(self)
    }

    isolated deinit {
        cancel()
    }
}

@MainActor
@safe package final class SDBusPendingCall {
    fileprivate var slot: OpaquePointer?
    fileprivate weak var owner: SDBusConnection?
    private var handler: (@MainActor (Result<SDBusMessage, DBusError>) -> Void)?

    fileprivate init(
        handler:
            @escaping @MainActor (
                Result<SDBusMessage, DBusError>
            ) -> Void
    ) {
        self.handler = handler
    }

    fileprivate func takeHandler() -> (
        @MainActor (Result<SDBusMessage, DBusError>) -> Void
    )? {
        let handler = handler
        self.handler = nil
        cancelSlot()
        return handler
    }

    package func cancel() {
        handler = nil
        cancelSlot()
    }

    private func cancelSlot() {
        if let slot = unsafe slot {
            unsafe self.slot = nil
            unsafe sd_bus_slot_unref(slot)
        }
        let owner = owner
        self.owner = nil
        owner?.pendingCallDidFinish(self)
    }

    isolated deinit {
        cancel()
    }
}

/// Concrete owner for one nonblocking sd-bus connection.
///
/// It centralizes raw handles, slot lifetime, callbacks, polling, async calls,
/// object registration, and message construction. Protocol-specific services
/// retain this owner but never import libsystemd themselves.
struct SDBusEventLoopOperations {
    var fileDescriptor: @MainActor () -> Int32
    var pollEvents: @MainActor () -> Int16
    var timeoutMicroseconds: @MainActor () -> UInt64?
    var process: @MainActor () -> Int32
    var flush: @MainActor () -> Int32
    var close: @MainActor () -> Void
}

@MainActor
@safe package final class SDBusConnection {
    private var bus: OpaquePointer?
    private var injectedEventLoop: SDBusEventLoopOperations?
    private var registrations: [ObjectIdentifier: SDBusObjectRegistration] = [:]
    private var pendingCalls: [ObjectIdentifier: SDBusPendingCall] = [:]

    package init(_ kind: DBusBus) throws(DBusError) {
        var handle: OpaquePointer?
        let result: Int32 =
            switch kind {
            case .session: unsafe sd_bus_open_user(&handle)
            case .system: unsafe sd_bus_open_system(&handle)
            }
        guard result >= 0, let handle = unsafe handle else {
            throw DBusError(errno: result, while: "opening the \(kind) bus")
        }
        unsafe bus = handle
    }

    /// Connect to `address`. A bus client says hello to a message bus; a
    /// peer-to-peer connection, such as systemd's private socket, does not.
    package init(address: String, busClient: Bool = true) throws(DBusError) {
        var handle: OpaquePointer?
        var result = unsafe sd_bus_new(&handle)
        guard result >= 0, let handle = unsafe handle else {
            throw DBusError(errno: result, while: "creating a D-Bus connection")
        }
        unsafe bus = handle
        result = address.withCString {
            unsafe sd_bus_set_address(handle, $0)
        }
        guard result >= 0 else {
            close()
            throw DBusError(errno: result, while: "setting the D-Bus address")
        }
        result = unsafe sd_bus_set_bus_client(handle, busClient ? 1 : 0)
        guard result >= 0 else {
            close()
            throw DBusError(errno: result, while: "configuring a D-Bus client")
        }
        result = unsafe sd_bus_start(handle)
        guard result >= 0 else {
            close()
            throw DBusError(errno: result, while: "starting a D-Bus connection")
        }
    }

    init(testing eventLoop: SDBusEventLoopOperations) {
        injectedEventLoop = eventLoop
    }

    isolated deinit {
        close()
    }

    package var isOpen: Bool {
        unsafe bus != nil || injectedEventLoop != nil
    }

    /// Whether the peer has accepted the connection, and a bus has named it.
    package var isReady: Bool {
        guard let bus = unsafe bus else { return false }
        return unsafe sd_bus_is_ready(bus) > 0
    }

    /// The name the bus gave this connection. Waits for the bus to answer
    /// until the connection is ready.
    package var uniqueName: String? {
        guard let bus = unsafe bus else { return nil }
        var value: UnsafePointer<CChar>?
        guard unsafe sd_bus_get_unique_name(bus, &value) >= 0,
            let value = unsafe value
        else {
            return nil
        }
        return unsafe String(cString: value)
    }

    package var fileDescriptor: Int32 {
        if let injectedEventLoop {
            return injectedEventLoop.fileDescriptor()
        }
        guard let bus = unsafe bus else { return -1 }
        let descriptor = unsafe sd_bus_get_fd(bus)
        return descriptor >= 0 ? descriptor : -1
    }

    package var pollEvents: Int16 {
        if let injectedEventLoop {
            return injectedEventLoop.pollEvents()
        }
        guard let bus = unsafe bus else { return 0 }
        let events = unsafe sd_bus_get_events(bus)
        return events >= 0 ? Int16(truncatingIfNeeded: events) : 0
    }

    package func timeoutMicroseconds() -> UInt64? {
        if let injectedEventLoop {
            return injectedEventLoop.timeoutMicroseconds()
        }
        guard let bus = unsafe bus else { return nil }
        var deadline: UInt64 = 0
        guard unsafe sd_bus_get_timeout(bus, &deadline) >= 0,
            deadline != UInt64.max
        else { return nil }
        let now = Self.monotonicMicroseconds()
        return deadline > now ? deadline - now : 0
    }

    /// Read, dispatch, and write what the socket takes now, without waiting.
    /// Messages it does not take stay queued, and `pollEvents` asks to write.
    /// A flush here would wait for a bus that accepts the connection and has
    /// not answered yet.
    @discardableResult
    package func process(
        unhandled: (@MainActor (borrowing SDBusMessage) -> Void)? = nil
    ) throws(DBusError) -> Bool {
        if let injectedEventLoop {
            var handled = false
            while true {
                let result = injectedEventLoop.process()
                if result < 0 {
                    throw DBusError(
                        errno: result,
                        while: "processing D-Bus")
                }
                if result == 0 { break }
                handled = true
            }
            return handled
        }
        guard let bus = unsafe bus else { return false }
        // An sd-bus callback is allowed to close this Swift owner or replace
        // the protocol service's connection. Keep the handle alive until the
        // active sd_bus_process call unwinds, and stop advancing it as soon as
        // ownership changes. Without this processing reference, unref'ing the
        // connection from an async reply callback leaves libsystemd resuming
        // against a released bus.
        guard let processingBus = unsafe sd_bus_ref(bus) else {
            return false
        }
        defer { unsafe sd_bus_unref(processingBus) }
        var handled = false
        while true {
            var message: OpaquePointer?
            let result =
                if unhandled != nil {
                    unsafe sd_bus_process(processingBus, &message)
                } else {
                    unsafe sd_bus_process(processingBus, nil)
                }
            // sd-bus transfers this reference to us. The reader borrows
            // it only for this callback, before the next dispatch.
            if let raw = unsafe message {
                unhandled?(unsafe SDBusMessage(raw))
                unsafe sd_bus_message_unref(raw)
            }
            if result < 0 {
                throw DBusError(errno: result, while: "processing D-Bus")
            }
            if result == 0 { break }
            handled = true
            if unsafe self.bus != bus { break }
        }
        return handled
    }

    package func registerFallback(
        path: String,
        handler: @escaping @MainActor (borrowing SDBusMessage) -> Int32
    ) throws(DBusError) -> SDBusObjectRegistration {
        guard let bus = unsafe bus else { throw DBusError.closed }
        let registration = SDBusObjectRegistration(handler: handler)
        var slot: OpaquePointer?
        let result = path.withCString {
            unsafe sd_bus_add_fallback(
                bus, &slot, $0, dbusObjectHandler,
                Unmanaged.passUnretained(registration).toOpaque())
        }
        guard result >= 0, let slot = unsafe slot else {
            throw DBusError(
                errno: result < 0 ? result : -EIO,
                while: "registering the D-Bus object subtree")
        }
        unsafe registration.slot = slot
        registration.owner = self
        registrations[ObjectIdentifier(registration)] = registration
        return registration
    }

    /// Call a method and wait for its reply, which `decode` reads; a reply
    /// `decode` cannot read throws.
    package func call<Value>(
        service: String,
        path: String,
        interface: String,
        member: String,
        encode: (inout SDBusMessageWriter) -> Int32 = { _ in 0 },
        decode: (borrowing SDBusMessage) -> Value?
    ) throws(DBusError) -> Value {
        guard let bus = unsafe bus else { throw DBusError.closed }
        var rawMessage: OpaquePointer?
        let created = unsafe sd_bus_message_new_method_call(
            bus, &rawMessage, service, path, interface, member)
        guard created >= 0, let rawMessage = unsafe rawMessage else {
            throw DBusError(
                errno: created, while: "building \(interface).\(member)")
        }
        defer { unsafe sd_bus_message_unref(rawMessage) }
        var writer = unsafe SDBusMessageWriter(rawMessage)
        let encoded = encode(&writer)
        guard encoded >= 0 else {
            throw DBusError(
                errno: encoded, while: "encoding \(interface).\(member)")
        }
        var error = unsafe sd_bus_error()
        unsafe bitmeadow_dbus_error_init(&error)
        defer { unsafe sd_bus_error_free(&error) }
        var rawReply: OpaquePointer?
        let result = unsafe sd_bus_call(bus, rawMessage, 0, &error, &rawReply)
        guard result >= 0, let rawReply = unsafe rawReply else {
            if unsafe bitmeadow_dbus_error_is_set(&error) != 0 {
                throw DBusError(
                    name: unsafe String(
                        cString: bitmeadow_dbus_error_name(&error)),
                    message: unsafe String(
                        cString: bitmeadow_dbus_error_message(&error)))
            }
            throw DBusError(
                errno: result < 0 ? result : -EIO,
                while: "calling \(interface).\(member)")
        }
        defer { unsafe sd_bus_message_unref(rawReply) }
        guard let value = decode(unsafe SDBusMessage(rawReply)) else {
            throw DBusError(
                name: "cloud.bitmeadow.DBus.Error.InvalidReply",
                message: "\(interface).\(member) replied with an unexpected body")
        }
        return value
    }

    @discardableResult
    package func callAsync(
        service: String,
        path: String,
        interface: String,
        member: String,
        encode: (inout SDBusMessageWriter) -> Int32 = { _ in 0 },
        completion:
            @escaping @MainActor (
                Result<SDBusMessage, DBusError>
            ) -> Void
    ) throws(DBusError) -> SDBusPendingCall {
        guard let bus = unsafe bus else { throw DBusError.closed }
        var rawMessage: OpaquePointer?
        let created = unsafe sd_bus_message_new_method_call(
            bus, &rawMessage, service, path, interface, member)
        guard created >= 0, let rawMessage = unsafe rawMessage else {
            throw DBusError(
                errno: created, while: "building \(interface).\(member)")
        }
        defer { unsafe sd_bus_message_unref(rawMessage) }
        var writer = unsafe SDBusMessageWriter(rawMessage)
        let encoded = encode(&writer)
        guard encoded >= 0 else {
            throw DBusError(
                errno: encoded, while: "encoding \(interface).\(member)")
        }

        let pending = SDBusPendingCall(handler: completion)
        var slot: OpaquePointer?
        let result = unsafe sd_bus_call_async(
            bus, &slot, rawMessage, dbusPendingCallHandler,
            Unmanaged.passUnretained(pending).toOpaque(), 0)
        guard result >= 0, let slot = unsafe slot else {
            throw DBusError(
                errno: result < 0 ? result : -EIO,
                while: "sending \(interface).\(member)")
        }
        unsafe pending.slot = slot
        pending.owner = self
        pendingCalls[ObjectIdentifier(pending)] = pending
        return pending
    }

    @discardableResult
    package func emitSignal(
        path: String,
        interface: String,
        member: String,
        encode: (inout SDBusMessageWriter) -> Int32
    ) -> Int32 {
        guard let bus = unsafe bus else { return -ENOTCONN }
        var rawMessage: OpaquePointer?
        let created = path.withCString { pathPointer in
            interface.withCString { interfacePointer in
                member.withCString { memberPointer in
                    unsafe sd_bus_message_new_signal(
                        bus, &rawMessage, pathPointer,
                        interfacePointer, memberPointer)
                }
            }
        }
        guard created >= 0, let rawMessage = unsafe rawMessage else {
            return created < 0 ? created : -EIO
        }
        defer { unsafe sd_bus_message_unref(rawMessage) }
        var writer = unsafe SDBusMessageWriter(rawMessage)
        let encoded = encode(&writer)
        guard encoded >= 0 else { return encoded }
        return unsafe sd_bus_send(bus, rawMessage, nil)
    }

    package func close(flush: Bool = true) {
        let livePending = Array(pendingCalls.values)
        pendingCalls.removeAll(keepingCapacity: false)
        for pending in livePending { pending.cancel() }
        let liveRegistrations = Array(registrations.values)
        registrations.removeAll(keepingCapacity: false)
        for registration in liveRegistrations { registration.cancel() }
        if let bus = unsafe bus {
            if flush { unsafe Self.drainWrites(bus) }
            unsafe sd_bus_unref(bus)
        }
        unsafe bus = nil
        if let injectedEventLoop {
            if flush { _ = injectedEventLoop.flush() }
            injectedEventLoop.close()
            self.injectedEventLoop = nil
        }
    }

    /// Write what a closing connection still has queued, for at most a quarter
    /// second: a bus that stopped reading must not keep its client from
    /// exiting. A connection that never became ready has sent nothing.
    private static func drainWrites(_ bus: OpaquePointer) {
        guard unsafe sd_bus_is_ready(bus) > 0 else { return }
        let deadline = monotonicMicroseconds() + 250_000
        while true {
            var queued: UInt64 = 0
            guard unsafe sd_bus_get_n_queued_write(bus, &queued) >= 0, queued > 0
            else { return }
            let now = monotonicMicroseconds()
            guard now < deadline else { return }
            let processed = unsafe sd_bus_process(bus, nil)
            guard processed >= 0 else { return }
            if processed == 0 {
                guard unsafe sd_bus_wait(bus, deadline - now) >= 0 else { return }
            }
        }
    }

    fileprivate func registrationDidCancel(
        _ registration: SDBusObjectRegistration
    ) {
        registrations.removeValue(forKey: ObjectIdentifier(registration))
    }

    fileprivate func pendingCallDidFinish(_ pending: SDBusPendingCall) {
        pendingCalls.removeValue(forKey: ObjectIdentifier(pending))
    }

    package var rawHandle: OpaquePointer? { unsafe bus }

    private static func monotonicMicroseconds() -> UInt64 {
        var now = timespec(tv_sec: 0, tv_nsec: 0)
        _ = unsafe clock_gettime(CLOCK_MONOTONIC, &now)
        let seconds = UInt64(max(0, now.tv_sec))
        let microseconds = UInt64(max(0, now.tv_nsec)) / 1_000
        let multiplied = seconds.multipliedReportingOverflow(by: 1_000_000)
        guard !multiplied.overflow else { return .max }
        let added = multiplied.partialValue.addingReportingOverflow(microseconds)
        return added.overflow ? .max : added.partialValue
    }
}
#endif
