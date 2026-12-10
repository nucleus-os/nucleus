import NucleusControlProtocol
import NucleusSessionProtocol

package enum ControlRoute: Equatable, Sendable {
    case local(ControlResponse)
    case configuration(ConfigurationSubscriptionRequest)
    case renderServer(RenderServerControlRequest)
    case unauthorized
}

/// Pure request classification: maps the public vocabulary onto the
/// session's configuration and the compositor's control channel.
package enum ControlRouting {
    package static func route(
        _ request: ControlRequest,
        configurationVersion: String,
        renderServerAvailability: ControlOwnerAvailability,
        hasElevatedCapability: Bool
    ) -> ControlRoute {
        switch request {
        case .version:
            return .local(
                .version(
                    ControlVersionInfo(
                        configurationService: ControlOwnerAvailability(
                            available: true, version: configurationVersion),
                        renderServer: renderServerAvailability)))
        case .configuration, .exportConfiguration:
            return .configuration(.export)
        case .reloadConfiguration:
            return .configuration(.reload)
        case .validateConfiguration(let source):
            return .configuration(.validate(source: source))
        case .replaceConfiguration(let source):
            guard hasElevatedCapability else { return .unauthorized }
            return .configuration(.replace(source: source))
        case .outputs:
            return renderServerAvailability.available
                ? .renderServer(.outputs)
                : unavailable
        case .binds:
            return renderServerAvailability.available
                ? .renderServer(.activeBindings)
                : unavailable
        case .action(let action):
            return renderServerAvailability.available
                ? .renderServer(.action(action))
                : unavailable
        }
    }

    private static var unavailable: ControlRoute {
        .local(
            .error(
                ControlFailure(
                    code: .ownerUnavailable,
                    message: "request owner is unavailable")))
    }

    package static func failure(
        code: OwnerControlFailureCode?,
        message: String?
    ) -> ControlFailure {
        let publicCode: ControlErrorCode
        switch code {
        case .unavailable:
            publicCode = .ownerUnavailable
        case .staleGeneration:
            publicCode = .staleGeneration
        case .unauthorized:
            publicCode = .unauthorized
        case .invalidRequest:
            publicCode = .invalidRequest
        case .rejected, .none:
            publicCode = .rejected
        case .internalTransport:
            publicCode = .internalTransport
        }
        return ControlFailure(
            code: publicCode,
            message: message ?? "owner rejected the request")
    }
}
