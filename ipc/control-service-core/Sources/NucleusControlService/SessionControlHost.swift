import Foundation
import Glibc
import NucleusConfig
package import NucleusConfigService
import NucleusControlProtocol
import NucleusIPCTransport
package import NucleusLinuxReactor
import NucleusSessionProtocol

package enum SessionControlHostFailure: Error, CustomStringConvertible {
    case socketDirectory(String)

    package var description: String {
        switch self {
        case .socketDirectory(let path):
            "control socket directory must be an owner-only directory: \(path)"
        }
    }
}

/// The session's control socket: `nucleus msg` connects here, and each request
/// is answered by the session's configuration or by the compositor.
///
/// It accepts only the user's own user ID. Replacing the configuration takes
/// the elevated capability, which the client passes as a descriptor and the
/// host compares with its own. Like `SessionConfigurationHost`, it has no
/// loop of its own: the session merges `interests` into its reactor wait and
/// hands every event to `handle(_:)`. A relaunched compositor's control
/// channel replaces its predecessor's through `attachRenderServer(_:)`.
@MainActor
package final class SessionControlHost {
    private struct PendingRequest {
        let connection: PacketConnection
        let requestID: ControlRequestID
        let ownerRequestID: OwnerControlRequestID
        let deadlineNanoseconds: UInt64
    }

    /// Set on every token this host owns, so its tokens never collide with
    /// the session's or the configuration host's.
    package static let tokenBit: UInt64 = 1 << 60
    private static let listenerToken = tokenBit | 1
    private static let maximumRequestBytes = 64 * 1024
    private static let requestTimeoutNanoseconds: UInt64 = 5_000_000_000

    private let configuration: SessionConfigurationHost
    private let socketPath: String
    private let listener: PacketListener
    private let elevatedCapability: Int32
    private var clients: [UInt64: PacketConnection] = [:]
    private var renderServer: PacketConnection?
    private var renderServerToken: UInt64 = 0
    private var renderAvailability = ControlOwnerAvailability(available: false)
    private var renderIdentity: RenderServerControlPublication?
    private var pendingRenderServer: PendingRequest?
    private var nextToken: UInt64 = 2
    private var nextOwnerRequestID: UInt64 = 1

    /// Listen at `control.sock` in `socketDirectory`, which must be an
    /// owner-only directory. The host takes `elevatedCapability`.
    package init(
        socketDirectory: String,
        configuration: SessionConfigurationHost,
        elevatedCapability: Int32
    ) throws {
        try Self.validateSocketDirectory(socketDirectory)
        socketPath = socketDirectory + "/control.sock"
        listener = try PacketListener(path: socketPath, mode: 0o600, nonblocking: true)
        self.configuration = configuration
        self.elevatedCapability = elevatedCapability
    }

    isolated deinit {
        _ = close(elevatedCapability)
    }

    /// Answer render-server requests over `descriptor`, which the host takes,
    /// replacing the previous compositor's channel and failing its pending
    /// request.
    package func attachRenderServer(_ descriptor: Int32) {
        renderServerUnavailable("owner endpoint replaced")
        renderServer = PacketConnection(owning: descriptor)
        renderServerToken = takeToken()
    }

    /// Remove the socket's name, so no new client reaches a session that is
    /// ending.
    package func revokePublicAccess() {
        if unsafe unlink(socketPath) != 0, errno != ENOENT {
            diagnostic("failed to revoke public control socket: errno \(errno)")
        }
    }

    /// What the host waits on: the socket, its clients, and the compositor.
    package var interests: [LinuxReactorInterest] {
        expirePendingRequest()
        var interests = [
            LinuxReactorInterest(
                token: Self.listenerToken,
                fileDescriptor: listener.fileDescriptor,
                events: Int16(POLLIN))
        ]
        if let renderServer {
            interests.append(
                LinuxReactorInterest(
                    token: renderServerToken,
                    fileDescriptor: renderServer.fileDescriptor,
                    events: Int16(POLLIN)))
        }
        interests += clients.map {
            LinuxReactorInterest(
                token: $0.key, fileDescriptor: $0.value.fileDescriptor,
                events: Int16(POLLIN))
        }
        return interests
    }

    /// How long the session may wait before the host needs another turn: the
    /// deadline of the request the compositor has not answered.
    package var wakeAfterNanoseconds: UInt64? {
        pendingRenderServer.map {
            let now = Self.now()
            return $0.deadlineNanoseconds > now ? $0.deadlineNanoseconds - now : 0
        }
    }

    /// Handle `event` if one of this host's tokens raised it; whether it did.
    @discardableResult
    package func handle(_ event: LinuxReactorEvent) -> Bool {
        guard event.token & Self.tokenBit != 0 else { return false }
        let result = LinuxPollResult(returnedEvents: event.returnedEvents)
        if event.token == Self.listenerToken {
            if result.isReadable { acceptClients() }
        } else if renderServer != nil, event.token == renderServerToken {
            if result.isReadable {
                receiveRenderServerPublication()
            } else if result.isTerminal {
                renderServer = nil
                renderServerUnavailable("owner channel became terminal")
            }
        } else if let connection = clients.removeValue(forKey: event.token) {
            if result.isReadable { processClient(connection) }
        }
        return true
    }

    private func takeToken() -> UInt64 {
        defer { nextToken += 1 }
        return nextToken | Self.tokenBit
    }

    private func acceptClients() {
        while let connection = try? listener.accept() {
            guard connection.peerCredentials?.userID == geteuid(),
                Self.makeNonblocking(connection.fileDescriptor)
            else { continue }
            clients[takeToken()] = connection
        }
    }

    private func processClient(_ connection: PacketConnection) {
        guard
            let packet = try? connection.receive(
                maximumBytes: Self.maximumRequestBytes,
                maximumDescriptors: 1),
            let envelope = try? ControlCoding.decoder().decode(
                ControlRequestEnvelope.self,
                from: Data(packet.bytes))
        else { return }
        guard envelope.protocolVersion == ControlProtocolVersion.current else {
            respond(
                .error(
                    ControlFailure(
                        code: .unsupportedVersion,
                        message: "unsupported control protocol version")),
                requestID: envelope.requestID,
                to: connection)
            return
        }
        let needsElevation: Bool
        if case .replaceConfiguration = envelope.request {
            needsElevation = true
        } else {
            needsElevation = false
        }
        guard packet.descriptors.count == (needsElevation ? 1 : 0) else {
            respond(
                .error(
                    ControlFailure(
                        code: packet.descriptors.isEmpty
                            ? .unauthorized : .invalidRequest,
                        message: packet.descriptors.isEmpty
                            ? "request requires an elevated capability"
                            : "request carried unexpected descriptors")),
                requestID: envelope.requestID,
                to: connection)
            return
        }
        let elevated =
            packet.descriptors.first.map { capabilityMatches($0.rawValue) } ?? false
        let route = ControlRouting.route(
            envelope.request,
            configurationVersion: configurationVersion,
            renderServerAvailability: renderAvailability,
            hasElevatedCapability: elevated)
        switch route {
        case .local(let response):
            respond(response, requestID: envelope.requestID, to: connection)
        case .unauthorized:
            respond(
                .error(
                    ControlFailure(
                        code: .unauthorized,
                        message: "elevated capability was not granted")),
                requestID: envelope.requestID,
                to: connection)
        case .configuration(let request):
            respond(
                publicConfigurationResponse(
                    configuration.answerControlRequest(request)),
                requestID: envelope.requestID,
                to: connection)
        case .renderServer(let request):
            guard pendingRenderServer == nil else {
                respond(
                    .error(
                        ControlFailure(
                            code: .ownerUnavailable,
                            message: "request owner is busy")),
                    requestID: envelope.requestID,
                    to: connection)
                return
            }
            guard let renderServer else {
                respondUnavailable(requestID: envelope.requestID, to: connection)
                return
            }
            let ownerID = OwnerControlRequestID(rawValue: nextOwnerRequestID)
            nextOwnerRequestID &+= 1
            do {
                try renderServer.send(
                    OwnerControlCodec.encode(
                        RenderServerControlRequestEnvelope(
                            requestID: ownerID,
                            request: request)))
                pendingRenderServer = PendingRequest(
                    connection: connection,
                    requestID: envelope.requestID,
                    ownerRequestID: ownerID,
                    deadlineNanoseconds: Self.now() + Self.requestTimeoutNanoseconds)
            } catch {
                renderServerUnavailable("owner request send failed: \(error)")
                respondUnavailable(requestID: envelope.requestID, to: connection)
            }
        }
    }

    private var configurationVersion: String {
        "nucleus-configuration-schema \(NucleusConfiguration.currentVersion)"
    }

    private func publicConfigurationResponse(
        _ publication: ConfigurationPublication
    ) -> ControlResponse {
        switch publication.kind {
        case .exported:
            .configuration(
                ControlConfigurationSnapshot(
                    canonicalSource: publication.exportedSource ?? "",
                    configuredEpochHigh: publication.epoch.high,
                    configuredEpochLow: publication.epoch.low,
                    configuredGeneration: publication.generation.rawValue,
                    renderServerAppliedGeneration:
                        renderIdentity?.appliedConfigurationGeneration.rawValue))
        case .validated:
            .validation(publication.diagnostics.map(\.message))
        case .accepted:
            .completed
        case .rejected:
            .error(
                ControlFailure(
                    code: .rejected,
                    message: publication.rejection ?? "request rejected"))
        case .ready, .snapshot, .diagnostics:
            .error(
                ControlFailure(
                    code: .internalTransport,
                    message: "configuration owner returned an invalid response"))
        }
    }

    private func receiveRenderServerPublication() {
        guard let renderServer else { return }
        do {
            let packet = try renderServer.receive(
                maximumBytes: OwnerControlCodec.maximumMessageBytes,
                maximumDescriptors: 0)
            let publication = try OwnerControlCodec.decode(
                RenderServerControlPublication.self,
                from: packet.bytes)
            guard publication.protocolVersion == SessionProtocolVersion.current
            else {
                renderServerUnavailable("owner protocol version mismatch")
                return
            }
            renderIdentity = publication
            renderAvailability = ControlOwnerAvailability(
                available: true,
                version: publication.version ?? renderAvailability.version)
            if publication.result == .ready { return }
            guard let pending = pendingRenderServer,
                publication.requestID == pending.ownerRequestID
            else {
                renderServerUnavailable("unexpected owner response identity")
                return
            }
            respond(
                publicRenderResponse(publication),
                requestID: pending.requestID,
                to: pending.connection)
            pendingRenderServer = nil
        } catch {
            renderServerUnavailable("owner response decoding failed: \(error)")
        }
    }

    private func publicRenderResponse(
        _ publication: RenderServerControlPublication
    ) -> ControlResponse {
        switch publication.result {
        case .accepted:
            return .accepted
        case .completed:
            if let outputs = publication.outputs {
                return .outputs(
                    ControlOutputSnapshot(
                        outputs: outputs.map {
                            ControlOutput(
                                id: .init(rawValue: $0.id),
                                name: $0.name,
                                width: $0.width,
                                height: $0.height,
                                refreshMillihertz: $0.refreshMillihertz,
                                scale: $0.scale,
                                x: $0.x,
                                y: $0.y,
                                enabled: $0.enabled,
                                color: $0.color,
                                colorProfileError: $0.colorProfileError)
                        },
                        appliedConfigurationGeneration:
                            publication.appliedConfigurationGeneration.rawValue))
            }
            if let binds = publication.activeBindings {
                return .binds(
                    ControlBindingSnapshot(
                        binds: binds,
                        appliedConfigurationGeneration:
                            publication.appliedConfigurationGeneration.rawValue))
            }
            if let version = publication.version {
                return .version(
                    ControlVersionInfo(
                        configurationService: ControlOwnerAvailability(
                            available: true, version: configurationVersion),
                        renderServer: ControlOwnerAvailability(
                            available: true, version: version)))
            }
            return .completed
        case .unavailable:
            return .error(
                ControlRouting.failure(
                    code: publication.failureCode ?? .unavailable,
                    message: publication.rejection
                        ?? "render-server operation is unavailable"))
        case .rejected:
            return .error(
                ControlRouting.failure(
                    code: publication.failureCode,
                    message: publication.rejection))
        case .ready:
            return .error(
                ControlFailure(
                    code: .internalTransport,
                    message: "render server returned an invalid response"))
        }
    }

    private func capabilityMatches(_ descriptor: Int32) -> Bool {
        var expected = stat()
        var actual = stat()
        let expectedResult = unsafe fstat(elevatedCapability, &expected)
        let actualResult = unsafe fstat(descriptor, &actual)
        return expectedResult == 0 && actualResult == 0
            && expected.st_dev == actual.st_dev
            && expected.st_ino == actual.st_ino
    }

    private func expirePendingRequest() {
        guard let pending = pendingRenderServer,
            pending.deadlineNanoseconds <= Self.now()
        else { return }
        respondUnavailable(requestID: pending.requestID, to: pending.connection)
        pendingRenderServer = nil
    }

    private func renderServerUnavailable(_ reason: String) {
        if renderServer != nil || pendingRenderServer != nil {
            diagnostic("render server unavailable: \(reason)")
        }
        renderAvailability = ControlOwnerAvailability(available: false)
        renderIdentity = nil
        guard let pending = pendingRenderServer else { return }
        respondUnavailable(requestID: pending.requestID, to: pending.connection)
        pendingRenderServer = nil
    }

    private func respondUnavailable(
        requestID: ControlRequestID,
        to connection: PacketConnection
    ) {
        respond(
            .error(
                ControlFailure(
                    code: .ownerUnavailable,
                    message: "request owner is unavailable")),
            requestID: requestID,
            to: connection)
    }

    private func respond(
        _ response: ControlResponse,
        requestID: ControlRequestID,
        to connection: PacketConnection
    ) {
        let envelope = ControlResponseEnvelope(requestID: requestID, response: response)
        guard let bytes = try? ControlCoding.packet(envelope) else { return }
        try? connection.send(bytes)
    }

    private static func validateSocketDirectory(_ path: String) throws {
        var metadata = stat()
        guard unsafe lstat(path, &metadata) == 0,
            metadata.st_uid == geteuid(),
            metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
            metadata.st_mode & 0o077 == 0
        else { throw SessionControlHostFailure.socketDirectory(path) }
    }

    private static func makeNonblocking(_ descriptor: Int32) -> Bool {
        let flags = fcntl(descriptor, F_GETFL)
        return flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0
    }

    private static func now() -> UInt64 {
        var value = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(CLOCK_MONOTONIC, &value)
        return UInt64(value.tv_sec) * 1_000_000_000 + UInt64(value.tv_nsec)
    }

    private func diagnostic(_ value: String) {
        let message = "nucleus-session: control: \(value)\n"
        _ = message.withCString { unsafe write(STDERR_FILENO, $0, strlen($0)) }
    }
}
