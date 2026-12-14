#if os(Linux)
import Glibc
package import NucleusApp
import NucleusDiagnostics
internal import NucleusWindowClientContracts
internal import NucleusWindowClientHost
import NucleusWindowClientProcessC
import NucleusWindowClientWayland

/// Install process signal policy before any presentation worker starts.
@MainActor
package enum LinuxApplicationAssembly {
    private static let requiredCapabilities: [NucleusDesktopCapabilityKind] = [
        .compositor, .windowManagement, .viewporter, .fractionalScale,
    ]

    /// Connect to the session's Wayland compositor and bring up the renderer.
    /// Returns nil when there is no compositor, when it lacks xdg-shell,
    /// `wp_viewporter`, or `wp_fractional_scale_manager_v1`, or when no Vulkan
    /// device can present to it.
    package static func makeHost() -> (any PlatformAppHost)? {
        let log = NucleusLogger(subsystem: "linux-host")
        // Blocked before the renderer starts worker threads, which inherit
        // the mask, so the signalfd is the only delivery path.
        let exitSignalFileDescriptor = nucleus_window_client_create_exit_signal_fd()
        guard exitSignalFileDescriptor >= 0 else {
            log.error("cannot install the process-exit signal descriptor")
            return nil
        }
        guard let renderWake = NucleusDesktopRenderWakeSink() else {
            close(exitSignalFileDescriptor)
            log.error("cannot create the render wake descriptor")
            return nil
        }
        guard
            let desktop = NucleusDesktopHost(
                asyncRenderWakeSink: renderWake)
        else {
            close(exitSignalFileDescriptor)
            log.error("no Wayland compositor with a Vulkan-presentable device")
            return nil
        }
        let missing = Self.requiredCapabilities.filter {
            desktop.capability(for: $0)?.isValid != true
        }
        guard missing.isEmpty else {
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
