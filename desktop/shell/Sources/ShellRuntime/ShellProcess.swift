import BitmeadowConfig
import BitmeadowDiagnostics
internal import BitmeadowSessionProtocol

#if canImport(Glibc)
import Glibc
#endif

/// Runs one native shell process against the inherited session contract.
///
/// The executable target intentionally delegates its complete composition root
/// here so loading `BitmeadowShell` loads exactly one first-party framework:
/// `BitmeadowShellKit`.
@MainActor
package func runShell() async -> Int32 {
    let socket: String?
    if let value = unsafe getenv("WAYLAND_DISPLAY") {
        socket = unsafe String(cString: value)
    } else {
        socket = nil
    }

    let configuration: SessionConfiguration
    let liveConfiguration: ShellConfiguration
    let configurationEpoch: ConfigurationServiceEpoch
    let configurationGeneration: ConfigurationGeneration
    let configurationChannel: ConfigurationClientChannel
    let readiness: SessionReadinessReporter?
    let policyChannel: ShellPolicyChannel?
    let waylandDescriptor: Int32?
    do {
        configuration = try SessionConfiguration.inherited()
        guard
            let inheritedChannel =
                try ConfigurationClientChannel.inherited()
        else {
            throw ConfigurationChannelFailure.invalidDescriptor("<missing>")
        }
        let publication = try inheritedChannel.subscribe(as: .shell)
        guard let projection = publication.shellConfiguration else {
            throw ConfigurationChannelFailure.unexpectedPublication
        }
        for diagnostic in publication.diagnostics {
            BitmeadowLogger(subsystem: "shell").error(
                "config: \(diagnostic.message)")
        }
        try inheritedChannel.acknowledge(publication)
        liveConfiguration = projection
        configurationEpoch = publication.epoch
        configurationGeneration = publication.generation
        configurationChannel = inheritedChannel
        readiness = try SessionReadinessReporter.inherited(role: .shell)
        policyChannel = try ShellPolicyChannel.inherited()
        waylandDescriptor = try ShellWaylandConnection.inherited()
        guard waylandDescriptor != nil else {
            throw ShellWaylandConnectionFailure.invalidDescriptor("<missing>")
        }
    } catch {
        BitmeadowLogger(subsystem: "shell").error(
            "invalid session readiness channel: \(error)")
        return 1
    }

    // The host releases everything it holds when it is released, so it must
    // not outlive its run: a reference cycle would leave the authentication
    // helper and bus connections to process exit.
    weak var released: ShellHost?
    var compositorLost = false
    do {
        guard
            let host = await ShellHost(
                socketName: socket,
                waylandDescriptor: waylandDescriptor,
                configuration: configuration,
                liveConfiguration: liveConfiguration,
                configurationEpoch: configurationEpoch,
                configurationGeneration: configurationGeneration,
                configurationChannel: configurationChannel,
                policyChannel: policyChannel)
        else {
            BitmeadowLogger(subsystem: "shell").error(
                "could not connect to the compositor "
                    + "(WAYLAND_DISPLAY=\(socket ?? "<default>")) or bring up the render device")
            return 1
        }
        released = host
        await host.run(readinessReporter: readiness)
        compositorLost = host.client.isCompositorDisconnected
    }
    if released != nil {
        BitmeadowLogger(subsystem: "shell").error(
            "the shell host outlived its run: a reference cycle holds it")
    }
    return compositorLost ? SessionChildExit.compositorLost : 0
}
