import Glibc
import NucleusConfigIO
package import NucleusLinuxReactor
package import NucleusSessionProtocol

private enum HostFailure: Error {
    case endpointClosed
}

/// The session's configuration: the active generation, the watch on the
/// configuration document, and the endpoints of the subscribers it publishes
/// to. The session's control socket calls `answerControlRequest(_:)`.
///
/// It runs on the session process's main actor and has no loop of its own:
/// the session merges `interests` into its reactor wait and hands every event
/// to `handle(_:)`. A relaunched child's new endpoint replaces its previous
/// one through `attach(_:descriptor:)` and subscribes to the current
/// generation. An invalid reload keeps the last valid generation and reaches
/// every subscriber as diagnostics.
@MainActor
package final class SessionConfigurationHost {
    private struct Endpoint {
        let descriptor: Int32
        let token: UInt64
        var subscribed = false
    }

    /// Set on every token this host owns, so its tokens never collide with
    /// the session's.
    package static let tokenBit: UInt64 = 1 << 61
    /// How long the session waits before retrying a configuration watch that
    /// could not be established, as when the directory does not exist yet.
    package static let watchRetryNanoseconds: UInt64 = 250_000_000

    private var state: ConfigurationServiceState
    private let activeFile: ActiveConfigurationFile?
    private var watcher: LinuxFileWatcher?
    private var watcherToken: UInt64 = 0
    private var endpoints: [ConfigurationCapability: Endpoint] = [:]
    private var nextToken: UInt64 = 1

    /// Load the configuration document at `path`, or defaults without one,
    /// and watch it.
    package init(
        epoch: ConfigurationServiceEpoch = .random(),
        path: String? = ConfigFile.defaultPath()
    ) {
        activeFile = ActiveConfigurationFile(path: path)
        state = ConfigurationServiceState(
            epoch: epoch,
            startup: activeFile?.load() ?? .loaded(.defaults, warnings: []))
        establishWatch()
    }

    isolated deinit {
        for endpoint in endpoints.values { _ = close(endpoint.descriptor) }
    }

    /// The active generation.
    package var snapshot: ConfigurationServiceSnapshot { state.snapshot }

    /// Serve `capability` over `descriptor`, which the host takes, replacing
    /// and closing the endpoint that served it before.
    package func attach(_ capability: ConfigurationCapability, descriptor: Int32) {
        if let previous = endpoints[capability] { _ = close(previous.descriptor) }
        endpoints[capability] = Endpoint(descriptor: descriptor, token: takeToken())
    }

    /// What the host waits on: its endpoints and the configuration watch.
    package var interests: [LinuxReactorInterest] {
        establishWatch()
        var interests = endpoints.values.map {
            LinuxReactorInterest(
                token: $0.token, fileDescriptor: $0.descriptor, events: Int16(POLLIN))
        }
        if let watcher {
            interests.append(
                LinuxReactorInterest(
                    token: watcherToken, fileDescriptor: watcher.fileDescriptor,
                    events: Int16(POLLIN)))
        }
        return interests
    }

    /// How long the session may wait before the host needs another turn: a
    /// watch retry while the configuration document cannot be watched.
    package var wakeAfterNanoseconds: UInt64? {
        watcher == nil && activeFile != nil ? Self.watchRetryNanoseconds : nil
    }

    /// Handle `event` if one of this host's tokens raised it; whether it did.
    @discardableResult
    package func handle(_ event: LinuxReactorEvent) -> Bool {
        guard event.token & Self.tokenBit != 0 else { return false }
        if watcher != nil, event.token == watcherToken {
            processWatcher()
            return true
        }
        guard
            let (capability, _) = endpoints.first(where: { $0.value.token == event.token })
        else { return true }
        let result = LinuxPollResult(returnedEvents: event.returnedEvents)
        if result.isReadable {
            do {
                try processRequest(for: capability)
            } catch {
                disconnect(capability)
            }
        } else if result.isTerminal {
            disconnect(capability)
        }
        return true
    }

    private func takeToken() -> UInt64 {
        defer { nextToken += 1 }
        return nextToken | Self.tokenBit
    }

    private func establishWatch() {
        guard watcher == nil, let activeFile else { return }
        watcher = LinuxFileWatcher(path: activeFile.path)
        if watcher != nil { watcherToken = takeToken() }
    }

    private func descriptor(of capability: ConfigurationCapability) throws -> Int32 {
        guard let endpoint = endpoints[capability] else { throw HostFailure.endpointClosed }
        return endpoint.descriptor
    }

    private func disconnect(_ capability: ConfigurationCapability) {
        guard let endpoint = endpoints.removeValue(forKey: capability) else { return }
        _ = close(endpoint.descriptor)
    }

    private func processWatcher() {
        guard let watcher else { return }
        var observed: LinuxFileWatcher.Change?
        watcher.onChange = { observed = $0 }
        _ = watcher.process()
        guard let change = observed else { return }
        if change.watchInvalidated { self.watcher = nil }
        let update: ConfigurationServiceUpdate
        if change.removed {
            update = state.fileRemoved()
        } else if change.contentChanged, let activeFile {
            update = state.reload(activeFile.load())
        } else {
            return
        }
        publish(update)
    }

    /// Answer a request from the session's control socket. Control holds no
    /// channel of its own: the session calls this directly.
    package func answerControlRequest(
        _ request: ConfigurationSubscriptionRequest
    ) -> ConfigurationPublication {
        reply(to: request, from: .control)
    }

    private func processRequest(for capability: ConfigurationCapability) throws {
        let bytes = try SessionChannel.receive(
            from: try descriptor(of: capability),
            maximumBytes: ConfigurationSubscriptionCodec.maximumMessageBytes)
        let envelope = try ConfigurationSubscriptionCodec.decode(
            ConfigurationSubscriptionRequest.self,
            from: bytes)
        guard envelope.protocolVersion == SessionProtocolVersion.current else {
            try send(rejection("unsupported protocol version"), to: capability)
            return
        }
        let request = envelope.payload
        let response = reply(to: request, from: capability)
        if request.operation == .subscribe, response.kind == .snapshot {
            endpoints[capability]?.subscribed = true
        }
        try send(response, to: capability)
    }

    /// The one publication that answers `request` from a holder of
    /// `capability`. A reload or replacement also publishes to subscribers.
    private func reply(
        to request: ConfigurationSubscriptionRequest,
        from capability: ConfigurationCapability
    ) -> ConfigurationPublication {
        let grantedRole = capability.subscriberRole
        switch request.operation {
        case .subscribe:
            guard let grantedRole, request.role == grantedRole else {
                return rejection("subscriber role does not match channel")
            }
            return state.snapshot.publication(for: grantedRole)
        case .currentSnapshot:
            guard let grantedRole else { return unauthorized }
            return state.snapshot.publication(for: grantedRole)
        case .acknowledge, .reject:
            guard grantedRole != nil,
                request.epoch == state.snapshot.epoch,
                request.generation == state.snapshot.generation
            else { return rejection("stale configuration identity") }
            return .accepted(
                epoch: state.snapshot.epoch,
                generation: state.snapshot.generation)
        case .reload:
            guard capability == .control, let activeFile else { return unauthorized }
            let update = state.reload(activeFile.load())
            publish(update)
            return currentResult(update)
        case .validate:
            guard capability == .control, let source = request.source else {
                return unauthorized
            }
            return state.validate(source: source)
        case .replace:
            guard capability == .control, let source = request.source,
                let activeFile
            else { return unauthorized }
            do {
                let update = try state.replace(source: source, activeFile: activeFile)
                publish(update)
                return currentResult(update)
            } catch {
                return rejection("replacement configuration is invalid")
            }
        case .export:
            guard capability == .control else { return unauthorized }
            do {
                return try state.export()
            } catch {
                return rejection("configuration export failed")
            }
        }
    }

    private func currentResult(
        _ update: ConfigurationServiceUpdate
    ) -> ConfigurationPublication {
        switch update {
        case .diagnostics(let diagnostics), .unchanged(let diagnostics):
            .validated(
                epoch: state.snapshot.epoch,
                generation: state.snapshot.generation,
                diagnostics: diagnostics)
        case .adopted:
            .accepted(
                epoch: state.snapshot.epoch,
                generation: state.snapshot.generation)
        }
    }

    private var unauthorized: ConfigurationPublication {
        rejection("operation is not granted by this channel")
    }

    private func rejection(_ reason: String) -> ConfigurationPublication {
        .rejected(
            epoch: state.snapshot.epoch,
            generation: state.snapshot.generation,
            reason: reason)
    }

    private func publish(_ update: ConfigurationServiceUpdate) {
        switch update {
        case .unchanged:
            break
        case .diagnostics(let diagnostics):
            let publication = ConfigurationPublication.diagnostics(
                epoch: state.snapshot.epoch,
                generation: state.snapshot.generation,
                diagnostics: diagnostics)
            for (capability, endpoint) in endpoints where endpoint.subscribed {
                try? send(publication, to: capability)
            }
        case .adopted(let snapshot):
            for (capability, endpoint) in endpoints where endpoint.subscribed {
                guard let role = capability.subscriberRole else { continue }
                try? send(snapshot.publication(for: role), to: capability)
            }
        }
    }

    private func send(
        _ publication: ConfigurationPublication,
        to capability: ConfigurationCapability
    ) throws {
        let bytes = try ConfigurationSubscriptionCodec.encode(
            ConfigurationSubscriptionEnvelope(payload: publication))
        try SessionChannel.send(bytes, to: try descriptor(of: capability))
    }
}

extension ConfigurationServiceEpoch {
    /// A fresh epoch, so a subscriber can tell this host's generations from
    /// any earlier session's.
    package static func random() -> ConfigurationServiceEpoch {
        ConfigurationServiceEpoch(
            high: UInt64(arc4random()) << 32 | UInt64(arc4random()),
            low: UInt64(arc4random()) << 32 | UInt64(arc4random()))
    }
}
