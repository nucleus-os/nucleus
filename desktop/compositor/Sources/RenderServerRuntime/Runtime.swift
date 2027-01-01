// The framework owns the complete render-server process lifecycle. The runtime remains
// main-actor isolated, but its reactor wait suspends that actor so unrelated
// UI, process, and service tasks can make progress between host events.
import Glibc
package import BitmeadowConfig
package import ControlTransport
package import BitmeadowSessionProtocol
internal import CompositorRendererLinux

/// How the compositor ended, which its process turns into how it exits.
package enum CompositorEnding: Sendable, Equatable {
    /// It ended everything it held, and exits with `status`.
    case finished(status: Int32)
    /// Its renderer's or display's thread did not come back from the
    /// driver, or its GPU finished nothing. Nothing ends that thread, and
    /// anything that runs after might call into the same driver, so the
    /// process ends at once with `status` and the kernel takes the devices
    /// back.
    case abandoned(status: Int32)
}

/// Clear the color programs a compositor that died left on the displays of the
/// session `configuration` describes.
package func clearDisplayColor(configuration: SessionConfiguration) {
    CompositorRendererLinux.clearDisplayColor(
        seat: configuration.seat, displays: configuration.displayDevicePaths)
}

@MainActor
package func runBitmeadowCompositor(
    configuration: SessionConfiguration = .defaults,
    liveConfiguration: RenderServerConfiguration =
        BitmeadowConfiguration.defaults.renderServerProjection,
    configurationEpoch: ConfigurationServiceEpoch =
        ConfigurationServiceEpoch(high: 0, low: 0),
    configurationGeneration: ConfigurationGeneration =
        ConfigurationGeneration(rawValue: 0),
    configurationChannel: ConfigurationClientChannel? = nil,
    controlChannel: CompositorControlChannel,
    shellPolicyAttachments:
        ShellPolicyAttachmentChannel? = nil,
    readinessReporter: SessionReadinessReporter? = nil,
    startsLocked: Bool = false
) async -> CompositorEnding {
    // Session-runtime isolation first: validate the launcher-provided runtime dir
    // or create + export the direct-run fallback, so XDG_RUNTIME_DIR is set before
    // the router adds its listen socket. Torn down after the loop returns.
    let session: SessionIsolation
    do {
        session = try SessionIsolation.start(.fromEnvironment())
    } catch {
        logRuntime("session isolation failed: \(error)")
        return .finished(status: 1)
    }
    defer { session.shutdown() }

    guard
        let runtime = CompositorRuntime(
            configuration: configuration,
            liveConfiguration: liveConfiguration,
            configurationEpoch: configurationEpoch,
            configurationGeneration: configurationGeneration,
            configurationChannel: configurationChannel,
            controlChannel: controlChannel,
            shellPolicyAttachments: shellPolicyAttachments,
            readinessReporter: readinessReporter,
            startsLocked: startsLocked,
            sessionBus: unsafe getenv("DBUS_SESSION_BUS_ADDRESS").map {
                unsafe String(cString: $0)
            })
    else { return .finished(status: 1) }
    guard await runtime.bringUp() else {
        return await runtime.teardown() ? .finished(status: 1) : .abandoned(status: 1)
    }
    await runtime.run()
    guard await runtime.teardown() else {
        return .abandoned(status: runtime.endsSession ? SessionChildExit.sessionCutShort : 1)
    }
    return .finished(status: runtime.endsSession ? SessionChildExit.sessionEnded : 0)
}
