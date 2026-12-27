#if os(Linux)
import Glibc
package import NucleusApp
import NucleusDiagnostics
internal import NucleusWindowClientContracts
internal import NucleusWindowClientHost
import WindowClientProcessC
package import WindowClientRender
import NucleusWindowClientWayland

/// Install process signal policy before any presentation worker starts.
@MainActor
package enum LinuxApplicationAssembly {
    private static let requiredCapabilities: [NucleusDesktopCapabilityKind] = [
        .compositor, .windowManagement, .viewporter, .fractionalScale,
    ]

    /// Only the standalone default enters the process loop. An installed host
    /// has already supplied its own loop and never reaches this entry point.
    /// `composer` draws the frames of its windows; without one, Graphite does.
    package static func run<A: App>(_ type: A.Type, composer: WindowComposer? = nil) -> Never {
        // Set the inherited mask before the run loop can start any workers.
        let exitSignalFileDescriptor = nucleus_window_client_create_exit_signal_fd()
        guard exitSignalFileDescriptor >= 0 else {
            NucleusLogger(subsystem: "linux-host").error(
                "cannot install the process-exit signal descriptor")
            exit(1)
        }
        NucleusDesktopHost.runMainLoop {
            guard
                let host = await makeHost(
                    exitSignalFileDescriptor: exitSignalFileDescriptor, composer: composer)
            else {
                return 1
            }
            do {
                try NucleusAppRuntime.start(type, on: host)
            } catch {
                NucleusLogger(subsystem: "linux-host").error("cannot start application: \(error)")
                await host.shutdown()
                return 1
            }
            let result = await host.serve()
            await host.shutdown()
            return result
        }
    }

    /// Connect to the session's Wayland compositor and bring up the renderer.
    /// Returns nil when there is no compositor, when it lacks xdg-shell,
    /// `wp_viewporter`, or `wp_fractional_scale_manager_v1`, or when no Vulkan
    /// device can present to it.
    private static func makeHost(
        exitSignalFileDescriptor: Int32, composer: WindowComposer?
    ) async -> NucleusLinuxHost? {
        let log = NucleusLogger(subsystem: "linux-host")
        guard let renderWake = NucleusDesktopRenderWakeSink() else {
            close(exitSignalFileDescriptor)
            log.error("cannot create the render wake descriptor")
            return nil
        }
        guard
            let desktop = await NucleusDesktopHost(
                asyncRenderWakeSink: renderWake, composer: composer)
        else {
            close(exitSignalFileDescriptor)
            log.error("no Wayland compositor with a Vulkan-presentable device")
            return nil
        }
        let missing = Self.requiredCapabilities.filter {
            desktop.capability(for: $0)?.isValid != true
        }
        guard missing.isEmpty else {
            desktop.renderer.stop()
            await desktop.renderer.termination.wait()
            close(exitSignalFileDescriptor)
            log.error(
                "the compositor lacks "
                    + missing.map(\.rawValue).joined(separator: ", "))
            return nil
        }
        return NucleusLinuxHost(
            desktop: desktop, renderWake: renderWake,
            exitSignalFileDescriptor: exitSignalFileDescriptor)
    }
}
#endif
