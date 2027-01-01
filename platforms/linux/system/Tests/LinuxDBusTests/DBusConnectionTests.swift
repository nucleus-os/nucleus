import Glibc
import LinuxDBusTestSupport
import Testing

@testable import LinuxDBus

@MainActor
private final class InjectedDBusEventLoop {
    var processResults: [Int32]
    var processCalls = 0
    var flushCalls = 0
    var closeCalls = 0

    init(processResults: [Int32]) {
        self.processResults = processResults
    }

    var operations: SDBusEventLoopOperations {
        SDBusEventLoopOperations(
            fileDescriptor: { 73 },
            pollEvents: { 5 },
            timeoutMicroseconds: { 11 },
            process: { [self] in
                processCalls += 1
                return processResults.isEmpty
                    ? 0 : processResults.removeFirst()
            },
            flush: { [self] in
                flushCalls += 1
                return 0
            },
            close: { [self] in closeCalls += 1 })
    }
}

/// The shared Linux D-Bus client seam, against a real bus daemon that each
/// test starts for itself. The machine's own buses play no part, so the suite
/// checks the same thing on every host.
@MainActor
@Suite struct DBusConnectionTests {
    private let bus: PrivateMessageBus

    init() throws {
        bus = try PrivateMessageBus()
    }

    private var nameOwnerChangedRule: String {
        """
        type='signal',\
        sender='org.freedesktop.DBus',\
        interface='org.freedesktop.DBus',\
        member='NameOwnerChanged'
        """
    }

    private func pump(
        _ connection: DBusConnection,
        until predicate: () -> Bool = { false }
    ) throws {
        for _ in 0..<50 {
            _ = try connection.process()
            if predicate() { return }
            wait(connection.fileDescriptor, connection.pollEvents)
        }
    }

    /// Wait for a connection's own interest, as its host's loop does:
    /// processing never waits. Bounded, since a quiet bus sends nothing.
    private func wait(_ descriptor: Int32, _ events: Int16) {
        var interest = pollfd(fd: descriptor, events: events, revents: 0)
        _ = unsafe poll(&interest, 1, 20)
    }

    // MARK: - Connecting

    /// Each kind opens the bus its own variable names. The other variable names
    /// a bus that does not exist, so reading the wrong one fails.
    @Test(arguments: [DBusBus.session, .system])
    func aConnectionOpensTheBusItsEnvironmentNames(kind: DBusBus) throws {
        let absent = "unix:path=/nonexistent/bitmeadow-bus"
        let variables = [
            "DBUS_SESSION_BUS_ADDRESS": kind == .session ? bus.address : absent,
            "DBUS_SYSTEM_BUS_ADDRESS": kind == .system ? bus.address : absent,
        ]
        let previous = variables.keys.map { name in
            (name, unsafe getenv(name).map { unsafe String(cString: $0) })
        }
        for (name, value) in variables { unsafe setenv(name, value, 1) }
        defer {
            for (name, value) in previous {
                if let value {
                    unsafe setenv(name, value, 1)
                } else {
                    unsafe unsetenv(name)
                }
            }
        }

        let connection = try DBusConnection(kind)
        #expect(connection.isOpen)
        #expect(connection.fileDescriptor >= 0)
        #expect(connection.kind == kind)
        try roundTrip(connection)
    }

    /// Closing is idempotent, and a closed connection reports itself closed
    /// rather than handing out a stale descriptor.
    @Test func closingIsIdempotentAndLeavesNoDescriptor() throws {
        let connection = try bus.connect()
        connection.close()
        connection.close()

        #expect(!connection.isOpen)
        #expect(connection.fileDescriptor == -1)
    }

    @Test func usingAClosedConnectionThrowsRatherThanCrashing() throws {
        let connection = try bus.connect()
        connection.close()

        #expect(throws: DBusError.self) {
            try connection.propertyString(
                service: "org.freedesktop.DBus", path: "/org/freedesktop/DBus",
                interface: "org.freedesktop.DBus", member: "Anything")
        }
    }

    // MARK: - Event-loop integration

    /// The connection reports what a poll loop needs: a descriptor, the events
    /// it wants, and how long the loop may sleep.
    @Test func theConnectionDescribesItsPollInterest() throws {
        let connection = try bus.connect()
        #expect(connection.pollEvents != 0, "it wants to read at rest")

        // A timeout of nil means "no deadline of my own", which is legitimate;
        // a value must be a plausible relative wait, not an absolute clock.
        if let timeout = connection.timeoutMicroseconds() {
            #expect(timeout < 60 * 60 * 1_000_000, "relative, not an absolute deadline")
        }
    }

    /// Processing converges: a bus with nothing left to say eventually reports
    /// no work. Bounded rather than asserted on the second call, because the
    /// daemon keeps announcing bus-wide traffic that has nothing to do with us.
    @Test func processingConvergesOnAQuietBus() throws {
        let connection = try bus.connect()
        var settled = false
        for _ in 0..<100 {
            if try connection.process() == false {
                settled = true
                break
            }
        }
        #expect(settled)
    }

    @Test func anAsyncCompletionMayCloseItsProcessingConnection() throws {
        let connection = try bus.open()
        var completed = false
        let pending = try connection.callAsync(
            service: "org.freedesktop.DBus",
            path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus.Peer",
            member: "Ping"
        ) { result in
            if case .failure(let error) = result {
                Issue.record("bus daemon Ping failed: \(error)")
            }
            completed = true
            connection.close(flush: false)
        }

        for _ in 0..<100 where !completed {
            _ = try connection.process()
            if !completed { wait(connection.fileDescriptor, connection.pollEvents) }
        }
        #expect(completed)
        #expect(!connection.isOpen)
        _ = pending
    }

    @Test func injectedTransportProcessesUntilIdleAndClosesExactlyOnce() throws {
        let eventLoop = InjectedDBusEventLoop(
            processResults: [1, 1, 0])
        let transport = SDBusConnection(
            testing: eventLoop.operations)
        let connection = DBusConnection(
            .session, testing: transport)

        #expect(connection.isOpen)
        #expect(connection.fileDescriptor == 73)
        #expect(connection.pollEvents == 5)
        #expect(connection.timeoutMicroseconds() == 11)
        #expect(try connection.process())
        #expect(eventLoop.processCalls == 3)
        #expect(eventLoop.flushCalls == 0, "a flush can wait for the bus")

        connection.close()
        connection.close()
        #expect(!connection.isOpen)
        #expect(connection.fileDescriptor == -1)
        #expect(eventLoop.flushCalls == 1)
        #expect(eventLoop.closeCalls == 1)
    }

    @Test func anInjectedProcessFailureRemainsTyped() {
        let processFailure = InjectedDBusEventLoop(
            processResults: [-ECONNRESET])
        let processConnection = DBusConnection(
            .session,
            testing: SDBusConnection(
                testing: processFailure.operations))
        do {
            _ = try processConnection.process()
            Issue.record("injected process failure unexpectedly succeeded")
        } catch {
            #expect(error.systemCode == -ECONNRESET)
            #expect(error.message.contains("processing D-Bus"))
        }
        #expect(processFailure.flushCalls == 0)
        processConnection.close()
    }

    // MARK: - Properties

    /// The bus daemon is the one peer guaranteed present, so it is what a real
    /// round trip can be tested against. `Peer.Ping` takes no arguments and
    /// returns nothing, which is the exact shape `call` supports.
    @Test func aMethodCallRoundTripsToTheBusDaemon() throws {
        let connection = try bus.connect()
        try connection.call(
            service: "org.freedesktop.DBus",
            path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus.Peer",
            member: "Ping")
    }

    @Test func callingAnAbsentServiceReportsItUnavailable() throws {
        let connection = try bus.connect()
        do {
            try connection.call(
                service: "cloud.bitmeadow.NoSuchService",
                path: "/cloud/bitmeadow/Nothing",
                interface: "org.freedesktop.DBus.Peer",
                member: "Ping")
            Issue.record("a call to an absent service should not succeed")
        } catch {
            #expect(error.isServiceUnavailable)
        }
    }

    /// Reading a property at the wrong type fails rather than returning
    /// nonsense. `Features` is an array of strings, not a string.
    @Test func aWronglyTypedPropertyReadFails() throws {
        let connection = try bus.connect()
        #expect(throws: DBusError.self) {
            try connection.propertyString(
                service: "org.freedesktop.DBus",
                path: "/org/freedesktop/DBus",
                interface: "org.freedesktop.DBus",
                member: "Features")
        }
    }

    @Test func anAbsentServiceReportsItselfUnavailable() throws {
        let connection = try bus.connect()
        do {
            _ = try connection.propertyString(
                service: "cloud.bitmeadow.NoSuchService",
                path: "/cloud/bitmeadow/Nothing",
                interface: "cloud.bitmeadow.Nothing",
                member: "Anything")
            Issue.record("a call to an absent service should not succeed")
        } catch {
            #expect(
                error.isServiceUnavailable,
                "classified as absent, not as broken: \(error.name)")
        }
    }

    @Test func desktopPortalSettingsReadCompletesAsynchronouslyAsOneSnapshot() throws {
        let client = try bus.connect()
        let server = try bus.open()
        let service = try #require(server.uniqueName)
        let path = "/cloud/bitmeadow/TestPortal"
        let interface = "cloud.bitmeadow.TestPortal.Settings"
        let registration = try server.registerFallback(path: path) { message in
            guard message.interface == interface,
                message.member == "ReadOne",
                let namespace = message.readString(),
                let key = message.readString()
            else {
                return message.replyError(
                    name: "org.freedesktop.DBus.Error.InvalidArgs",
                    message: "invalid fixture call")
            }
            switch (namespace, key) {
            case ("org.freedesktop.appearance", "color-scheme"):
                return message.reply { $0.variant(signature: "u") { $0.uint32(2) } }
            case ("org.freedesktop.appearance", "contrast"):
                return message.reply { $0.variant(signature: "u") { $0.uint32(1) } }
            case ("org.freedesktop.appearance", "reduced-motion"):
                return message.reply { $0.variant(signature: "b") { $0.boolean(true) } }
            case ("org.gnome.desktop.interface", "enable-animations"):
                return message.reply { $0.variant(signature: "b") { $0.boolean(false) } }
            case ("org.freedesktop.appearance", "reduced-transparency"):
                return message.reply { $0.variant(signature: "b") { $0.boolean(true) } }
            case ("org.freedesktop.appearance", "text-scale"):
                return message.replyError(
                    name: "org.freedesktop.portal.Error.NotFound",
                    message: "fixture exercises the fallback")
            case ("org.gnome.desktop.interface", "text-scaling-factor"):
                return message.reply { $0.variant(signature: "d") { $0.double(1.75) } }
            default:
                return message.replyError(
                    name: "org.freedesktop.portal.Error.NotFound",
                    message: "unknown fixture setting")
            }
        }
        defer { registration.cancel() }

        var snapshot: DesktopPortalSettings?
        let request = try client.readDesktopPortalSettings(
            service: service, path: path, interface: interface
        ) { snapshot = $0 }
        #expect(snapshot == nil, "queueing the batch never blocks for replies")

        for _ in 0..<100 where snapshot == nil {
            _ = try server.process()
            _ = try client.process()
            wait(server.fileDescriptor, server.pollEvents)
        }
        #expect(
            snapshot
                == DesktopPortalSettings(
                    colorScheme: 2,
                    contrast: 1,
                    reducesMotion: true,
                    animationsEnabled: false,
                    reducesTransparency: true,
                    textScale: 1.75))
        #expect(request.isFinished)
    }

    @Test func cancellingAQueuedPortalSnapshotSuppressesItsCompletion() throws {
        let client = try bus.connect()
        let server = try bus.open()
        let service = try #require(server.uniqueName)
        let path = "/cloud/bitmeadow/TestPortalCancellation"
        let registration = try server.registerFallback(path: path) { message in
            guard message.readString() != nil, message.readString() != nil else {
                return message.replyError(
                    name: "org.freedesktop.DBus.Error.InvalidArgs",
                    message: "invalid fixture call")
            }
            return message.reply { $0.variant(signature: "u") { $0.uint32(1) } }
        }
        defer { registration.cancel() }

        var completed = false
        let request = try client.readDesktopPortalSettings(
            service: service,
            path: path,
            interface: "cloud.bitmeadow.TestPortal.Settings"
        ) { _ in completed = true }
        request.cancel()
        request.cancel()
        for _ in 0..<20 {
            _ = try server.process()
            _ = try client.process()
            wait(server.fileDescriptor, server.pollEvents)
        }
        #expect(request.isFinished)
        #expect(!completed)
    }

    /// A widget for a service that is not running must render as unavailable
    /// rather than as an error, so this classification is load-bearing.
    @Test func serviceUnavailableIsDistinctFromOtherFailures() {
        let absent = DBusError(
            name: "org.freedesktop.DBus.Error.ServiceUnknown", message: "")
        let noOwner = DBusError(
            name: "org.freedesktop.DBus.Error.NameHasNoOwner", message: "")
        let refused = DBusError(
            name: "org.freedesktop.DBus.Error.AccessDenied", message: "")

        #expect(absent.isServiceUnavailable)
        #expect(noOwner.isServiceUnavailable)
        #expect(!refused.isServiceUnavailable, "denied is not absent")
    }

    // MARK: - Signals

    @Test func aSubscriptionInstallsAndCancels() throws {
        let connection = try bus.connect()
        let subscription = try connection.subscribe(
            matching: DBusConnection.propertiesChangedRule(
                service: "org.freedesktop.DBus",
                path: "/org/freedesktop/DBus",
                interface: "org.freedesktop.DBus")
        ) {}

        connection.cancel(subscription)
        #expect(subscription.isCancelled)
        // Cancelling twice is harmless.
        connection.cancel(subscription)
        subscription.cancel()
    }

    /// Wait until the bus has handled everything `connection` sent, such as a
    /// match, which it handles in order.
    private func roundTrip(_ connection: DBusConnection) throws {
        try connection.call(
            service: "org.freedesktop.DBus", path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus.Peer", member: "Ping")
    }

    /// Subscribing, reading properties, processing, and closing all return on
    /// a bus that accepted the connection and never answers. Waiting for it
    /// would end in a timeout, which throws.
    @Test func anUnansweringBusHoldsUpNothing() throws {
        let listener = socket(
            AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        try #require(listener >= 0)
        defer { close(listener) }
        // An abstract name follows a zero byte and leaves no file behind.
        let name = "bitmeadow-unanswering-bus-\(getpid())"
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { path in
            for (index, byte) in name.utf8.enumerated() { unsafe path[index + 1] = byte }
        }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + 1 + name.utf8.count)
        let bound = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe bind(listener, $0, length)
            }
        }
        try #require(bound == 0 && listen(listener, 4) == 0)

        let connection = DBusConnection(
            .session, testing: try SDBusConnection(address: "unix:abstract=\(name)"))
        var fired = 0
        let subscription = try connection.subscribe(matching: nameOwnerChangedRule) {
            fired += 1
        }
        var results = 0
        try connection.readProperties(
            service: "org.freedesktop.DBus", path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus"
        ) { _ in results += 1 }
        for _ in 0..<20 { _ = try connection.process() }

        #expect(connection.isOpen)
        #expect(connection.timeoutMicroseconds() != nil, "it gives the bus a deadline")
        #expect(fired == 0)
        #expect(results == 0)
        connection.close()
        #expect(subscription.isCancelled)
        #expect(results == 0, "closing cancels the read")
    }

    @Test func propertiesArriveTogetherWithoutUnsupportedTypes() throws {
        let client = try bus.connect()
        let server = try bus.open()
        let service = try #require(server.uniqueName)
        let entry = CChar(UInt8(ascii: "e"))
        let path = "/cloud/bitmeadow/TestProperties"
        let registration = try server.registerFallback(path: path) { message in
            guard message.member == "GetAll", message.readString() == "cloud.bitmeadow.Test" else {
                return message.replyError(
                    name: "org.freedesktop.DBus.Error.InvalidArgs",
                    message: "invalid fixture call")
            }
            return message.reply { writer in
                writer.container(type: CChar(UInt8(ascii: "a")), signature: "{sv}") { writer in
                    writer.container(type: entry, signature: "sv") {
                        $0.string("Present")
                        return $0.variant(signature: "b") { $0.boolean(true) }
                    }
                    writer.container(type: entry, signature: "sv") {
                        $0.string("Names")
                        return $0.variant(signature: "as") { $0.stringArray(["skipped"]) }
                    }
                    writer.container(type: entry, signature: "sv") {
                        $0.string("State")
                        return $0.variant(signature: "u") { $0.uint32(2) }
                    }
                    return writer.container(type: entry, signature: "sv") {
                        $0.string("Level")
                        return $0.variant(signature: "d") { $0.double(62.5) }
                    }
                }
            }
        }
        defer { registration.cancel() }

        var properties: [String: DBusPropertyValue]?
        try client.readProperties(
            service: service, path: path, interface: "cloud.bitmeadow.Test"
        ) { properties = try? $0.get() }
        #expect(properties == nil, "queueing the read never waits for its reply")
        for _ in 0..<100 where properties == nil {
            _ = try server.process()
            _ = try client.process()
            wait(server.fileDescriptor, server.pollEvents)
        }
        #expect(
            properties
                == ["Present": .boolean(true), "State": .uint32(2), "Level": .double(62.5)])
    }

    /// A malformed rule is refused as it is made rather than silently ignored,
    /// which is what stops a typo becoming a signal that never arrives.
    @Test func aMalformedMatchRuleIsRejected() throws {
        let connection = try bus.connect()
        #expect(throws: DBusError.self) {
            try connection.subscribe(matching: "this is not a match rule") {}
        }
    }

    /// A real signal arrives and reaches the handler. `NameOwnerChanged` fires
    /// whenever anything joins the bus, so opening a second connection provokes
    /// one without needing a cooperating peer.
    @Test func aSubscribedSignalReachesItsHandler() throws {
        let connection = try bus.connect()
        var fired = 0
        let subscription = try connection.subscribe(
            matching: nameOwnerChangedRule
        ) { fired += 1 }
        defer { subscription.cancel() }
        try roundTrip(connection)

        // A second connection claims a unique name, which the daemon announces.
        let provoker = try bus.connect()
        try roundTrip(provoker)
        provoker.close()

        // Pump until the announcement lands, bounded so a bus that never sends
        // one fails the expectation rather than hanging.
        for _ in 0..<50 where fired == 0 {
            _ = try connection.process()
            if fired == 0 { wait(connection.fileDescriptor, connection.pollEvents) }
        }
        #expect(fired > 0, "the signal reached the handler")
    }

    @Test func cancellingSynchronouslyStopsMatchingSignals() throws {
        let connection = try bus.connect()
        var fired = 0
        let subscription = try connection.subscribe(
            matching: nameOwnerChangedRule
        ) { fired += 1 }
        try roundTrip(connection)

        let firstProvoker = try bus.connect()
        try roundTrip(firstProvoker)
        try pump(connection) { fired > 0 }
        #expect(fired > 0, "the live subscription receives a matching signal")

        subscription.cancel()
        let deliveredBeforeCancellation = fired
        firstProvoker.close()
        let secondProvoker = try bus.connect()
        try roundTrip(secondProvoker)
        secondProvoker.close()
        try pump(connection)
        #expect(fired == deliveredBeforeCancellation)
    }

    @Test func droppingTheTokenSynchronouslyStopsMatchingSignals() throws {
        let connection = try bus.connect()
        var fired = 0
        var subscription: DBusSubscription? = try connection.subscribe(
            matching: nameOwnerChangedRule
        ) { fired += 1 }
        #expect(subscription != nil)
        try roundTrip(connection)

        let deliveredBeforeDrop = fired
        subscription = nil
        // The bus names the provoker, and so announces it, before it answers.
        let provoker = try bus.connect()
        try roundTrip(provoker)
        provoker.close()
        try pump(connection)
        #expect(fired == deliveredBeforeDrop)
    }

    @Test func closeCancelsEveryLiveTokenAndLaterCancellationIsHarmless() throws {
        let connection = try bus.connect()
        let first = try connection.subscribe(
            matching: nameOwnerChangedRule
        ) {}
        let second = try connection.subscribe(
            matching: nameOwnerChangedRule
        ) {}

        connection.close()
        #expect(first.isCancelled)
        #expect(second.isCancelled)
        first.cancel()
        second.cancel()
        connection.cancel(first)
        connection.cancel(second)
    }

    // MARK: - Match rules

    @Test func thePropertiesChangedRuleIsWellFormed() {
        let rule = DBusConnection.propertiesChangedRule(
            service: "org.freedesktop.UPower",
            path: "/org/freedesktop/UPower/devices/DisplayDevice",
            interface: "org.freedesktop.UPower.Device")

        #expect(rule.contains("type='signal'"))
        #expect(rule.contains("interface='org.freedesktop.DBus.Properties'"))
        #expect(rule.contains("member='PropertiesChanged'"))
        // arg0 is what keeps one object's signals from waking every observer of
        // every other interface on it.
        #expect(rule.contains("arg0='org.freedesktop.UPower.Device'"))
        #expect(!rule.contains(" "), "no stray whitespace the daemon would reject")
    }
}
