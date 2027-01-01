import Foundation
import Glibc
import BitmeadowConfig
package import ConfigService
package import ControlProtocol
import ControlTransport
import BitmeadowPresentation
import IPCTransport
package import LinuxReactor
import BitmeadowSessionProtocol

package enum SessionControlHostFailure: Error, CustomStringConvertible {
    case socketDirectory(String)

    package var description: String {
        switch self {
        case .socketDirectory(let path):
            "control socket directory must be an owner-only directory: \(path)"
        }
    }
}

/// The session's control socket: `nucomp msg` connects here, and each request
/// is answered by the session's configuration or by the compositor. A `watch`
/// keeps its connection and streams the compositor's events on it.
///
/// It accepts only the user's own user ID. Replacing the configuration takes
/// the elevated capability, which the client passes as a descriptor and the
/// host compares with its own. Like `SessionConfigurationHost`, it has no
/// loop of its own: the session merges `interests` into its reactor wait and
/// hands every event to `handle(_:)`. A relaunched compositor's control
/// channel replaces its predecessor's through `attachCompositor(_:)`.
///
/// A `record` keeps its connection too, and the compositor's recorded frames
/// follow on it until the client closes it.
///
/// The host never blocks on a client: a watcher or recorder whose socket
/// fills ends with a `watchOverflow` error.
@MainActor
package final class SessionControlHost {
    private struct PendingRequest {
        let connection: PacketConnection
        let requestID: ControlRequestID
        let deadlineNanoseconds: UInt64
    }

    private struct Watcher {
        let connection: PacketConnection
        let requestID: ControlRequestID
        let watch: ControlWatch
        /// When each output last sent this watcher a `frame-presented` event.
        var lastFrameNanoseconds: [OutputID: UInt64] = [:]
        /// Whether it was told it is watching: once the compositor confirmed
        /// a subscription made with it, so every event after reaches it.
        var watching = false
        /// Why the stream ended, still to send once the socket has room, and
        /// when to give up on that.
        var ending: (failure: ControlFailure, deadlineNanoseconds: UInt64)?
    }

    private struct Recorder {
        let connection: PacketConnection
        let requestID: ControlRequestID
        /// The compositor's identifier for the `record` request.
        let id: UInt64
        /// Why the stream ended, still to send once the socket has room, and
        /// when to give up on that.
        var ending: (failure: ControlFailure, deadlineNanoseconds: UInt64)?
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
    private var watchers: [UInt64: Watcher] = [:]
    private var recorders: [UInt64: Recorder] = [:]
    private var compositor: CompositorControlChannel?
    private var compositorToken: UInt64 = 0
    private var compositorAvailability = ControlOwnerAvailability(available: false)
    private var compositorAppliedGeneration: UInt64?
    /// Whether the session is locked, as its compositor last reported. It
    /// outlives that compositor, whose replacement starts as locked.
    package private(set) var sessionLocked = false
    /// The subscription last sent to the compositor.
    private var subscription: ControlWatch?
    /// The subscription the compositor last confirmed it streams.
    private var confirmedSubscription: ControlWatch?
    private var pending: [UInt64: PendingRequest] = [:]
    /// Starts the applications `launch` requests name, and calls its
    /// completion once with the reply, on the main actor; launches fail
    /// while it is nil.
    package var launcher: ((ControlLaunch, @escaping @MainActor (ControlResponse) -> Void) -> Void)?
    private var nextToken: UInt64 = 2
    private var nextRequestID: UInt64 = 1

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

    /// Answer compositor requests over `descriptor`, which the host takes,
    /// replacing the previous compositor's channel: its pending requests
    /// fail and its watchers' streams end.
    package func attachCompositor(_ descriptor: Int32) {
        // The previous compositor may have locked the session just before it
        // exited. Its channel does not block, so this ends at its last message.
        while let last = try? compositor?.receive(CompositorControlOutbound.self) {
            if case .sessionLocked(let locked) = last.value { sessionLocked = locked }
        }
        compositorUnavailable("owner endpoint replaced")
        let channel = CompositorControlChannel(owning: descriptor)
        if !channel.makeSendsNonblocking() {
            diagnostic("compositor control channel stays blocking: errno \(errno)")
        }
        compositor = channel
        compositorToken = takeToken()
    }

    /// Remove the socket's name, so no new client reaches a session that is
    /// ending.
    package func revokePublicAccess() {
        if unsafe unlink(socketPath) != 0, errno != ENOENT {
            diagnostic("failed to revoke public control socket: errno \(errno)")
        }
    }

    /// What the host waits on: the socket, its clients, its watchers, and the
    /// compositor.
    package var interests: [LinuxReactorInterest] {
        expirePendingRequests()
        var interests = [
            LinuxReactorInterest(
                token: Self.listenerToken,
                fileDescriptor: listener.fileDescriptor,
                events: Int16(POLLIN))
        ]
        if let compositor {
            interests.append(
                LinuxReactorInterest(
                    token: compositorToken,
                    fileDescriptor: compositor.fileDescriptor,
                    events: Int16(POLLIN)))
        }
        interests += clients.map {
            LinuxReactorInterest(
                token: $0.key, fileDescriptor: $0.value.fileDescriptor,
                events: Int16(POLLIN))
        }
        // A watcher sends nothing after its request: readiness means it
        // closed its end. One whose stream is ending also waits for room to
        // send why.
        interests += watchers.map {
            LinuxReactorInterest(
                token: $0.key, fileDescriptor: $0.value.connection.fileDescriptor,
                events: Int16($0.value.ending == nil ? POLLIN : POLLIN | POLLOUT))
        }
        // A recorder, likewise, only closes its end.
        interests += recorders.map {
            LinuxReactorInterest(
                token: $0.key, fileDescriptor: $0.value.connection.fileDescriptor,
                events: Int16($0.value.ending == nil ? POLLIN : POLLIN | POLLOUT))
        }
        return interests
    }

    /// How long the session may wait before the host needs another turn: the
    /// earliest deadline of a request the compositor has not answered.
    package var wakeAfterNanoseconds: UInt64? {
        (pending.values.map(\.deadlineNanoseconds)
            + watchers.values.compactMap(\.ending?.deadlineNanoseconds)
            + recorders.values.compactMap(\.ending?.deadlineNanoseconds)).min().map {
                let now = Self.now()
                return $0 > now ? $0 - now : 0
            }
    }

    /// Handle `event` if one of this host's tokens raised it; whether it did.
    @discardableResult
    package func handle(_ event: LinuxReactorEvent) -> Bool {
        guard event.token & Self.tokenBit != 0 else { return false }
        let result = LinuxPollResult(returnedEvents: event.returnedEvents)
        if event.token == Self.listenerToken {
            if result.isReadable { acceptClients() }
        } else if compositor != nil, event.token == compositorToken {
            if result.isReadable {
                receiveCompositorMessage()
            } else if result.isTerminal {
                compositor = nil
                compositorUnavailable("owner channel became terminal")
            }
        } else if let connection = clients.removeValue(forKey: event.token) {
            if result.isReadable { processClient(connection, token: event.token) }
        } else if let watcher = watchers[event.token] {
            if let ending = watcher.ending, result.isWritable {
                respond(
                    .error(ending.failure), requestID: watcher.requestID, to: watcher.connection)
            }
            watchers[event.token] = nil
            updateSubscription()
        } else if let recorder = recorders.removeValue(forKey: event.token) {
            if let ending = recorder.ending {
                if result.isWritable {
                    respond(
                        .error(ending.failure), requestID: recorder.requestID,
                        to: recorder.connection)
                }
            } else {
                stopRecording(recorder.id)
            }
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

    private func processClient(_ connection: PacketConnection, token: UInt64) {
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
            compositorAvailability: compositorAvailability,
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
        case .launch(let launch):
            guard let launcher else {
                respond(
                    .error(
                        ControlFailure(code: .rejected, message: "the session launches nothing")),
                    requestID: envelope.requestID, to: connection)
                return
            }
            let requestID = envelope.requestID
            launcher(launch) { [weak self] response in
                self?.respond(response, requestID: requestID, to: connection)
            }
        case .watch(let watch):
            // Told it is watching once the compositor streams for it.
            watchers[token] = Watcher(
                connection: connection, requestID: envelope.requestID, watch: watch)
            updateSubscription()
            acknowledgeWatchers()
        case .compositor(let request):
            guard let compositor else {
                respond(
                    .error(ControlRouting.unavailableFailure),
                    requestID: envelope.requestID, to: connection)
                return
            }
            let id = nextRequestID
            nextRequestID &+= 1
            do {
                try compositor.send(CompositorControlInbound.request(id: id, request))
                pending[id] = PendingRequest(
                    connection: connection,
                    requestID: envelope.requestID,
                    deadlineNanoseconds: Self.now() + Self.requestTimeoutNanoseconds)
            } catch {
                compositorUnavailable("owner request send failed: \(error)")
                respond(
                    .error(ControlRouting.unavailableFailure),
                    requestID: envelope.requestID, to: connection)
            }
        }
    }

    /// Tell the compositor what the watchers together want: events while
    /// any watches, and frames at the fastest rate any asks.
    private func updateSubscription() {
        let live = watchers.values.filter { $0.ending == nil }
        let wanted =
            live.isEmpty
            ? nil
            : ControlWatch(framesPerSecond: live.map(\.watch.framesPerSecond).max() ?? 0)
        guard wanted != subscription, let compositor else { return }
        do {
            try compositor.send(CompositorControlInbound.subscribe(wanted))
            subscription = wanted
        } catch {
            compositorUnavailable("owner subscription send failed: \(error)")
        }
    }

    /// Tell each watcher not yet told that it is watching, once the
    /// compositor confirmed the subscription that includes it.
    private func acknowledgeWatchers() {
        guard compositor != nil, confirmedSubscription != nil,
            confirmedSubscription == subscription
        else { return }
        for (token, var watcher) in watchers where !watcher.watching && watcher.ending == nil {
            guard respond(.watching, requestID: watcher.requestID, to: watcher.connection) else {
                watchers[token] = nil
                continue
            }
            watcher.watching = true
            watchers[token] = watcher
        }
        updateSubscription()
    }

    private var configurationVersion: String {
        "bitmeadow-configuration-schema \(BitmeadowConfiguration.currentVersion)"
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
                    renderServerAppliedGeneration: compositorAppliedGeneration))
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

    private func receiveCompositorMessage() {
        guard let compositor else { return }
        let message: CompositorControlOutbound
        let descriptors: [OwnedFileDescriptor]
        do {
            (message, descriptors) = try compositor.receive(CompositorControlOutbound.self)
        } catch {
            // A closed or reset channel stays readable: stop waiting on it
            // until the supervisor attaches the next compositor's.
            compositorUnavailable("owner message decoding failed: \(error)")
            self.compositor = nil
            return
        }
        switch message {
        case .ready(let version, let generation):
            compositorAvailability = ControlOwnerAvailability(available: true, version: version)
            compositorAppliedGeneration = generation
            subscription = nil
            confirmedSubscription = nil
            updateSubscription()
        case .sessionLocked(let locked):
            sessionLocked = locked
        case .subscribed(let watch):
            confirmedSubscription = watch
            acknowledgeWatchers()
        case .configurationApplied(let generation):
            compositorAppliedGeneration = generation
        case .response(let id, let response):
            // A request that timed out has already been answered; a recording
            // it started stops.
            guard let request = pending.removeValue(forKey: id) else {
                if case .recording = response { stopRecording(id) }
                return
            }
            let sent = respond(
                response, requestID: request.requestID, to: request.connection,
                descriptors: descriptors.map(\.rawValue))
            if case .recording = response {
                guard sent else { return stopRecording(id) }
                recorders[takeToken()] = Recorder(
                    connection: request.connection, requestID: request.requestID, id: id)
            }
        case .recordedFrame(let id, let frame):
            guard let token = recorders.first(where: { $0.value.id == id })?.key,
                let recorder = recorders[token], recorder.ending == nil
            else { return }
            if !respond(
                .recordedFrame(frame), requestID: recorder.requestID, to: recorder.connection)
            {
                stopRecording(id)
                endRecorder(
                    token,
                    ControlFailure(
                        code: .watchOverflow,
                        message: "the recorder fell behind the recording's frames"))
            }
        case .recordingEnded(let id, let failure):
            guard let token = recorders.first(where: { $0.value.id == id })?.key else { return }
            endRecorder(token, failure)
        case .events(let events):
            for (token, watcher) in watchers where watcher.watching && watcher.ending == nil {
                if !deliver(events, to: token, watcher) {
                    endWatcher(
                        token,
                        ControlFailure(
                            code: .watchOverflow,
                            message: "the watcher fell behind the session's events"))
                }
            }
        case .eventsLost:
            endWatchers(
                ControlFailure(
                    code: .watchOverflow, message: "the compositor dropped events it could not send"
                ))
        }
    }

    /// Send `events` to the watcher, `frame-presented` ones no faster than it
    /// asked; false when its socket would block or failed.
    private func deliver(_ events: [ControlEvent], to token: UInt64, _ watcher: Watcher) -> Bool {
        var watcher = watcher
        let interval: UInt64 =
            watcher.watch.framesPerSecond == 0
            ? 0 : 1_000_000_000 / UInt64(watcher.watch.framesPerSecond)
        for event in events {
            if event.kind == .framePresented {
                guard interval > 0, let presentation = event.presentation else { continue }
                // One timed before the last follows it all the same: the time
                // of a cursor's move can be an estimate.
                if let last = watcher.lastFrameNanoseconds[presentation.output],
                    presentation.presentationNanoseconds >= last,
                    presentation.presentationNanoseconds < last &+ interval
                {
                    continue
                }
                watcher.lastFrameNanoseconds[presentation.output] =
                    presentation.presentationNanoseconds
            }
            guard respond(.event(event), requestID: watcher.requestID, to: watcher.connection)
            else { return false }
        }
        watchers[token] = watcher
        return true
    }

    /// End the watcher's stream with `failure`: at once when its socket has
    /// room, otherwise once it drains, within the request timeout.
    private func endWatcher(_ token: UInt64, _ failure: ControlFailure) {
        guard var watcher = watchers[token], watcher.ending == nil else { return }
        if respond(.error(failure), requestID: watcher.requestID, to: watcher.connection) {
            watchers[token] = nil
        } else {
            watcher.ending = (failure, Self.now() + Self.requestTimeoutNanoseconds)
            watchers[token] = watcher
        }
        updateSubscription()
    }

    private func endWatchers(_ failure: ControlFailure) {
        for token in Array(watchers.keys) { endWatcher(token, failure) }
    }

    /// End the recorder's stream with `failure`: at once when its socket has
    /// room, otherwise once it drains, within the request timeout.
    private func endRecorder(_ token: UInt64, _ failure: ControlFailure) {
        guard var recorder = recorders[token], recorder.ending == nil else { return }
        if respond(.error(failure), requestID: recorder.requestID, to: recorder.connection) {
            recorders[token] = nil
        } else {
            recorder.ending = (failure, Self.now() + Self.requestTimeoutNanoseconds)
            recorders[token] = recorder
        }
    }

    /// Tell the compositor to stop the recording `id`.
    private func stopRecording(_ id: UInt64) {
        guard let compositor else { return }
        do {
            try compositor.send(CompositorControlInbound.stopRecording(id: id))
        } catch {
            compositorUnavailable("owner recording stop send failed: \(error)")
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

    private func expirePendingRequests() {
        let now = Self.now()
        for (token, watcher) in watchers {
            if let ending = watcher.ending, ending.deadlineNanoseconds <= now {
                watchers[token] = nil
            }
        }
        for (token, recorder) in recorders {
            if let ending = recorder.ending, ending.deadlineNanoseconds <= now {
                recorders[token] = nil
            }
        }
        for (id, request) in pending where request.deadlineNanoseconds <= now {
            pending[id] = nil
            respond(
                .error(ControlRouting.unavailableFailure),
                requestID: request.requestID, to: request.connection)
        }
    }

    private func compositorUnavailable(_ reason: String) {
        if compositor != nil || !pending.isEmpty || !watchers.isEmpty || !recorders.isEmpty {
            diagnostic("render server unavailable: \(reason)")
        }
        compositorAvailability = ControlOwnerAvailability(available: false)
        compositorAppliedGeneration = nil
        subscription = nil
        confirmedSubscription = nil
        for request in pending.values {
            respond(
                .error(ControlRouting.unavailableFailure),
                requestID: request.requestID, to: request.connection)
        }
        pending.removeAll()
        let failure = ControlFailure(
            code: .ownerRestarted, message: "the compositor serving the stream exited")
        for token in Array(watchers.keys) { endWatcher(token, failure) }
        for token in Array(recorders.keys) { endRecorder(token, failure) }
    }

    /// Send `response` without blocking; whether the client took it.
    @discardableResult
    private func respond(
        _ response: ControlResponse,
        requestID: ControlRequestID,
        to connection: PacketConnection,
        descriptors: [Int32] = []
    ) -> Bool {
        let envelope = ControlResponseEnvelope(requestID: requestID, response: response)
        guard let bytes = try? ControlCoding.packet(envelope) else { return false }
        return (try? connection.send(bytes, descriptors: descriptors)) != nil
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
        let message = "bitmeadow-session: control: \(value)\n"
        _ = message.withCString { unsafe write(STDERR_FILENO, $0, strlen($0)) }
    }
}
