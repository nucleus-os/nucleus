package import NucleusControlProtocol
import NucleusSessionProtocol

package enum ControlRoute: Equatable, Sendable {
    case local(ControlResponse)
    case configuration(ConfigurationSubscriptionRequest)
    /// The compositor answers it.
    case compositor(ControlRequest)
    /// The connection subscribes to the compositor's events.
    case watch(ControlWatch)
    /// The session starts the application.
    case launch(ControlLaunch)
    case unauthorized
}

/// Pure request classification: maps the public vocabulary onto the
/// session's configuration, the compositor, and its event stream.
package enum ControlRouting {
    package static func route(
        _ request: ControlRequest,
        configurationVersion: String,
        compositorAvailability: ControlOwnerAvailability,
        hasElevatedCapability: Bool
    ) -> ControlRoute {
        switch request {
        case .version:
            return .local(
                .version(
                    ControlVersionInfo(
                        configurationService: ControlOwnerAvailability(
                            available: true, version: configurationVersion),
                        renderServer: compositorAvailability)))
        case .configuration, .exportConfiguration:
            return .configuration(.export)
        case .reloadConfiguration:
            return .configuration(.reload)
        case .validateConfiguration(let source):
            return .configuration(.validate(source: source))
        case .replaceConfiguration(let source):
            guard hasElevatedCapability else { return .unauthorized }
            return .configuration(.replace(source: source))
        case .watch(let watch):
            return compositorAvailability.available ? .watch(watch) : unavailable
        case .launch(let launch):
            return .launch(launch)
        case .outputs, .binds, .action, .activateWindow, .windows, .frames, .capture, .record:
            return compositorAvailability.available ? .compositor(request) : unavailable
        }
    }

    package static var unavailable: ControlRoute {
        .local(.error(unavailableFailure))
    }

    package static let unavailableFailure = ControlFailure(
        code: .ownerUnavailable, message: "request owner is unavailable")
}
