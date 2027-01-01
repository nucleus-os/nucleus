import Glibc
import BitmeadowDiagnostics
import LinuxReactor
internal import RenderServerRuntime
import ControlTransport
import BitmeadowSessionProtocol

// Keep process policy here: decode launch state, enter the framework, map exit.
LinuxMainRunLoop.run {
    do {
        let session = try SessionConfiguration.inherited()
        if CommandLine.arguments.contains(SessionConfiguration.clearDisplayColorArgument) {
            clearDisplayColor(configuration: session)
            return 0
        }
        guard
            let configurationChannel =
                try ConfigurationClientChannel.inherited()
        else {
            throw ConfigurationChannelFailure.invalidDescriptor("<missing>")
        }
        let publication = try configurationChannel.subscribe(as: .renderServer)
        guard let liveConfiguration = publication.renderServerConfiguration else {
            throw ConfigurationChannelFailure.unexpectedPublication
        }
        for diagnostic in publication.diagnostics {
            BitmeadowLogger(subsystem: "compositor").error(
                "config: \(diagnostic.message)")
        }
        try configurationChannel.acknowledge(publication)
        let controlChannel = try CompositorControlChannel.inherited()
        let shellPolicyAttachments =
            try ShellPolicyAttachmentChannel.inherited()
        let readiness = try SessionReadinessReporter.inherited(role: .compositor)
        let ending = await runBitmeadowCompositor(
            configuration: session,
            liveConfiguration: liveConfiguration,
            configurationEpoch: publication.epoch,
            configurationGeneration: publication.generation,
            configurationChannel: configurationChannel,
            controlChannel: controlChannel,
            shellPolicyAttachments: shellPolicyAttachments,
            readinessReporter: readiness,
            startsLocked: CommandLine.arguments.contains(
                SessionConfiguration.sessionLockedArgument))
        switch ending {
        case .finished(let status):
            if status != 0, status != SessionChildExit.sessionEnded {
                BitmeadowLogger(subsystem: "compositor").error(
                    "render server terminated with status \(status)")
            }
            return status
        case .abandoned(let status):
            // No exit handler runs: one could wait in the driver the
            // abandoned thread never came back from.
            BitmeadowLogger(subsystem: "compositor").error(
                "render server abandoned a thread stuck in its driver")
            fflush(nil)
            _exit(status)
        }
    } catch {
        BitmeadowLogger(subsystem: "compositor").error(
            "invalid session launch contract: \(error)")
        return 1
    }
}
