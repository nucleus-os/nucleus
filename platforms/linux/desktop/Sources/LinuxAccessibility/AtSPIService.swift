import Foundation
import LinuxDBus
internal import LinuxReactor
package import BitmeadowUI
#if canImport(Tracy)
internal import Tracy
#endif

#if canImport(FoundationInternationalization)
import FoundationInternationalization
#endif

#if canImport(Glibc)
import Glibc
#endif

package struct AtSPIServiceError: Error, Sendable, Equatable {
    package var operation: String
    package var code: Int32
    /// The bus error's name and message, when the bus replied with one.
    package var detail: String?

    package init(operation: String, code: Int32, detail: String? = nil) {
        self.operation = operation
        self.code = code
        self.detail = detail
    }
}

struct AtSPILiveResourceCounts: Sendable, Equatable {
    var connections = 0
    var fallbackSlots = 0
}

/// Nonblocking AT-SPI2 provider driven by the shell's existing poll loop.
///
/// The adapter connects to the dedicated accessibility bus, registers one
/// fallback object subtree, and answers requests from its latest immutable
/// export snapshot. `process()` never waits for I/O. Actions, and questions
/// about collection items the snapshot leaves out, cross back into BitmeadowUI
/// on the UI actor.
@MainActor
package final class AtSPIService: LinuxReactorSource {
    private(set) static var liveResourceCounts =
        AtSPILiveResourceCounts()

    package var onAction: (@MainActor (AccessibilityActionRequest) -> Bool)?
    /// Answers for the collection items the export leaves out.
    weak var collections: AtSPIBridge?
    package var diagnosticHandler: (@MainActor @Sendable (AtSPIServiceError, UInt64) -> Void)?

    enum ConnectionPhase {
        case idle
        case discovering
        case connecting
        case embedding
        case ready
    }

    var connection: SDBusConnection?
    private var objectRegistration: SDBusObjectRegistration?
    private var pendingCall: SDBusPendingCall?
    var connectionPhase = ConnectionPhase.idle
    var model: AtSPIExportModel
    var uniqueName = ""
    var registryName = ""
    var registryPath = AtSPIExportModel.nullPath
    var applicationID: Int32 = 0
    var busAddress = ""
    let locale: String
    private var isClosed = false
    private var reconnectDeadlineMicroseconds: UInt64?
    private var pendingEvents: [AtSPIEvent] = []
    private let maximumPendingEvents = 256
    private var reportedDiagnostics: Set<DiagnosticKey> = []
    package private(set) var connectionGeneration: UInt64 = 0

    var applicationBusName: String { uniqueName }
    var queuedEventCount: Int { pendingEvents.count }

    package init(applicationName: String) {
        model = AtSPIExportModel(applicationName: applicationName)
        _ = model.apply(
            update: AccessibilityTreeUpdate(
                revision: 0,
                rootIDs: [],
                inserted: [],
                updated: [],
                removed: [],
                notifications: []))
        locale = Locale.current.identifier
        reconnectDeadlineMicroseconds = 0
    }

    isolated deinit {
        close()
    }

    package func close() {
        guard !isClosed else { return }
        isClosed = true
        reconnectDeadlineMicroseconds = nil
        pendingEvents.removeAll(keepingCapacity: false)
        onAction = nil
        disconnectTransport(flush: true)
    }

    package var fileDescriptor: Int32 {
        connection?.fileDescriptor ?? -1
    }

    package var pollEvents: Int16 {
        connection?.pollEvents ?? 0
    }

    package func timeoutMicroseconds() -> UInt64? {
        let current = Self.monotonicMicroseconds()
        var timeout = reconnectDeadlineMicroseconds.map {
            $0 > current ? $0 - current : 0
        }
        if let busTimeout = connection?.timeoutMicroseconds() {
            timeout = min(timeout ?? busTimeout, busTimeout)
        }
        return timeout
    }

    @discardableResult
    package func process() -> Bool {
        guard !isClosed else { return false }
        var changed = false
        if connection == nil {
            guard timeoutMicroseconds() == 0 else { return false }
            do {
                try beginConnectionAttempt()
                changed = true
            } catch {
                let failure = serviceFailure(
                    error, operation: "starting AT-SPI connection")
                transitionToReconnect(after: failure)
            }
        }
        guard let connection else { return changed }
        do {
            changed = try connection.process() || changed
            if connectionPhase == .connecting, let accessibilityBus = self.connection,
                accessibilityBus.isReady
            {
                try embedApplication(on: accessibilityBus)
                changed = true
            }
            return changed
        } catch {
            transitionToReconnect(
                after: serviceFailure(
                    error, operation: "processing accessibility bus"))
            return true
        }
    }

    func apply(update: AccessibilityTreeUpdate) {
        #if canImport(Tracy)
        let projection = Trace.beginZone("bitmeadow.atspi.project", color: Trace.Color.blue)
        #endif
        let exported = model.apply(update: update)
        #if canImport(Tracy)
        projection.end()
        Trace.plot("swift.bitmeadow.atspi.events", UInt64(exported.events.count))
        let delivery = Trace.beginZone("bitmeadow.atspi.deliver", color: Trace.Color.blue)
        defer { delivery.end() }
        #endif
        guard connectionPhase == .ready else {
            enqueue(events: exported.events)
            return
        }
        emitOrQueue(exported.events)
    }

    package func transportDidFail(
        operation: String
    ) {
        transportDidFail(operation: operation, code: -ECONNRESET)
    }

    package func transportDidFail(
        operation: String,
        code: Int32
    ) {
        guard !isClosed else { return }
        transitionToReconnect(
            after: AtSPIServiceError(
                operation: operation,
                code: code))
    }

    // MARK: - Connection and registration

    private struct DiagnosticKey: Hashable {
        var operation: String
        var generation: UInt64
    }

    package var isReady: Bool { connectionPhase == .ready }

    private func beginConnectionAttempt() throws(DBusError) {
        precondition(connection == nil && objectRegistration == nil)
        reconnectDeadlineMicroseconds = nil
        if let address = ProcessInfo.processInfo.environment[
            "AT_SPI_BUS_ADDRESS"],
            !address.isEmpty
        {
            try connectAccessibilityBus(address: address)
            return
        }

        let discovery = try SDBusConnection(.session)
        connection = discovery
        Self.liveResourceCounts.connections += 1
        connectionPhase = .discovering
        pendingCall = try discovery.callAsync(
            service: "org.a11y.Bus",
            path: "/org/a11y/bus",
            interface: "org.a11y.Bus",
            member: "GetAddress"
        ) { [weak self] result in
            self?.didDiscoverAccessibilityBus(result)
        }
    }

    private func didDiscoverAccessibilityBus(
        _ result: Result<SDBusMessage, DBusError>
    ) {
        guard !isClosed, connectionPhase == .discovering else { return }
        pendingCall = nil
        switch result {
        case .failure(let error):
            transitionToReconnect(
                after: serviceFailure(
                    error, operation: "querying AT-SPI bus address"))
        case .success(let message):
            guard let address = message.readString(), !address.isEmpty else {
                transitionToReconnect(
                    after: AtSPIServiceError(
                        operation: "decoding AT-SPI bus address",
                        code: -EBADMSG))
                return
            }
            closeConnection(flush: false)
            do {
                try connectAccessibilityBus(address: address)
            } catch {
                transitionToReconnect(
                    after: serviceFailure(
                        error, operation: "connecting to accessibility bus"))
            }
        }
    }

    private func connectAccessibilityBus(
        address: String
    ) throws(DBusError) {
        precondition(connection == nil && objectRegistration == nil)
        let accessibilityConnection = try SDBusConnection(address: address)
        connection = accessibilityConnection
        Self.liveResourceCounts.connections += 1
        busAddress = address
        connectionPhase = .connecting
    }

    /// Register with the AT-SPI registry, once the bus has named the
    /// connection the registry will call.
    private func embedApplication(
        on accessibilityConnection: SDBusConnection
    ) throws(DBusError) {
        guard let name = accessibilityConnection.uniqueName else {
            throw DBusError(
                name: "cloud.bitmeadow.DBus.Error.InvalidConnection",
                message: "The accessibility bus assigned no unique name")
        }
        uniqueName = name
        objectRegistration = try accessibilityConnection.registerFallback(
            path: "/org/a11y/atspi"
        ) { [weak self] message in
            guard let self else { return -ECANCELED }
            return self.handle(message)
        }
        Self.liveResourceCounts.fallbackSlots += 1
        connectionPhase = .embedding
        pendingCall = try accessibilityConnection.callAsync(
            service: "org.a11y.atspi.Registry",
            path: AtSPIExportModel.rootPath,
            interface: "org.a11y.atspi.Socket",
            member: "Embed",
            encode: {
                $0.objectReference(
                    busName: name,
                    path: AtSPIExportModel.rootPath)
            }
        ) { [weak self] result in
            self?.didEmbedApplication(result)
        }
    }

    private func didEmbedApplication(
        _ result: Result<SDBusMessage, DBusError>
    ) {
        guard !isClosed, connectionPhase == .embedding else { return }
        pendingCall = nil
        switch result {
        case .failure(let error):
            transitionToReconnect(
                after: serviceFailure(
                    error, operation: "registering with AT-SPI registry"))
            return
        case .success(let message):
            guard let reference = readObjectReference(message) else {
                transitionToReconnect(
                    after: AtSPIServiceError(
                        operation: "decoding AT-SPI registry reference",
                        code: -EBADMSG))
                return
            }
            registryName = reference.0
            registryPath = reference.1
        }

        connectionPhase = .ready
        connectionGeneration &+= 1
        precondition(
            connectionGeneration != 0,
            "AT-SPI connection generation exhausted")
        reconnectDeadlineMicroseconds = nil
        reportedDiagnostics.removeAll(keepingCapacity: true)
        let queued = pendingEvents
        pendingEvents.removeAll(keepingCapacity: true)
        emitOrQueue(queued)
    }

    private func disconnectTransport(flush: Bool) {
        pendingCall?.cancel()
        pendingCall = nil
        if let objectRegistration {
            objectRegistration.cancel()
            self.objectRegistration = nil
            Self.liveResourceCounts.fallbackSlots -= 1
        }
        closeConnection(flush: flush)
        connectionPhase = .idle
        uniqueName = ""
        registryName = ""
        registryPath = AtSPIExportModel.nullPath
    }

    private func closeConnection(flush: Bool) {
        guard let connection else { return }
        connection.close(flush: flush)
        self.connection = nil
        Self.liveResourceCounts.connections -= 1
    }

    func transitionToReconnect(after failure: AtSPIServiceError) {
        report(failure)
        disconnectTransport(flush: false)
        reconnectDeadlineMicroseconds = Self.monotonicMicroseconds()
            .saturatingAdd(250_000)
    }

    private func report(_ failure: AtSPIServiceError) {
        let key = DiagnosticKey(
            operation: failure.operation,
            generation: connectionGeneration)
        guard reportedDiagnostics.insert(key).inserted else { return }
        diagnosticHandler?(failure, connectionGeneration)
    }

    private func enqueue(events: [AtSPIEvent]) {
        guard !events.isEmpty else { return }
        let overflow = max(
            0,
            pendingEvents.count + events.count - maximumPendingEvents)
        if overflow > 0 {
            pendingEvents.removeFirst(min(overflow, pendingEvents.count))
        }
        pendingEvents.append(contentsOf: events.suffix(maximumPendingEvents))
        if pendingEvents.count > maximumPendingEvents {
            pendingEvents.removeFirst(
                pendingEvents.count - maximumPendingEvents)
        }
    }

    func emitOrQueue(_ events: [AtSPIEvent]) {
        for index in events.indices {
            guard emit(events[index]) else {
                enqueue(events: Array(events[index...]))
                return
            }
        }
    }

    private func serviceFailure(
        _ error: any Error,
        operation: String
    ) -> AtSPIServiceError {
        if let error = error as? AtSPIServiceError { return error }
        if let error = error as? DBusError {
            return AtSPIServiceError(
                operation: operation,
                code: error.systemCode ?? -EIO,
                detail: "\(error.name): \(error.message)")
        }
        return AtSPIServiceError(operation: operation, code: -EIO)
    }

    private static func monotonicMicroseconds() -> UInt64 {
        var now = timespec(tv_sec: 0, tv_nsec: 0)
        // `now` is a live, correctly aligned value for the duration of the C
        // call, and clock_gettime writes exactly one initialized timespec.
        let result = unsafe clock_gettime(CLOCK_MONOTONIC, &now)
        precondition(result == 0, "CLOCK_MONOTONIC is unavailable")
        let seconds = UInt64(max(0, now.tv_sec))
        let microseconds = UInt64(max(0, now.tv_nsec)) / 1_000
        return seconds.saturatingMultiply(1_000_000)
            .saturatingAdd(microseconds)
    }

}

extension UInt64 {
    fileprivate func saturatingAdd(_ other: UInt64) -> UInt64 {
        let result = addingReportingOverflow(other)
        return result.overflow ? .max : result.partialValue
    }

    fileprivate func saturatingMultiply(_ other: UInt64) -> UInt64 {
        let result = multipliedReportingOverflow(by: other)
        return result.overflow ? .max : result.partialValue
    }
}
