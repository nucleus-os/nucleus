import ArgumentParser
import Foundation
import Glibc
import SessionSupervision
import NucleusSessionProtocol

struct Session: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a Nucleus session.",
        discussion: """
            Constructs the session's private environment, starts its D-Bus \
            daemon, the compositor, and the shell, and supervises them until \
            the session ends. The compositor defaults to the NucleusCompositor \
            beside this command, and the shell to the NucleusShell beside it.

            With --validate, checks the environment of the process that runs \
            it, a client the session launched, against the session contract \
            instead.
            """)

    @Option(help: "Record the latest session milestone in this file.")
    var statusFile: String?

    @Option(help: "The output scale.")
    var outputScale: Double?

    @Flag(help: "Enable the Vulkan validation layer in the compositor.")
    var vulkanValidation = false

    @Flag(help: "Trace the compositor's Wayland protocol traffic.")
    var traceProtocol = false

    @Flag(help: "Trace the compositor's DRM frame demand.")
    var traceDrmDemand = false

    @Option(help: "The DRM primary node to display on, such as /dev/dri/card1.")
    var displayDevice: String?

    @Option(
        help: """
            The DRM render node of the GPU to render on, such as /dev/dri/renderD128. \
            It must be the GPU that drives the display, unless the display has no GPU of its own.
            """)
    var renderDevice: String?

    @Option(help: "The udev seat whose display and input devices the session takes.")
    var seat: String?

    @Option(help: "The wallpaper image.")
    var wallpaper: String?

    @Option(help: "The Xwayland executable.")
    var xwayland: String?

    @Option(help: "How long the compositor and the shell may each take to start.")
    var startupTimeoutSeconds: Int32 = 30

    @Option(help: "The shell executable. If missing, the installed NucleusShell handles recovery.")
    var shell: String?

    @Flag(
        name: .customLong("validate"),
        help: "Check this process's environment against the session contract.")
    var validateEnvironment = false

    @Argument(parsing: .postTerminator, help: "The compositor and its arguments, after --.")
    var compositor: [String] = []

    func validate() throws {
        guard (1...600).contains(startupTimeoutSeconds) else {
            throw ValidationError("--startup-timeout-seconds must be between 1 and 600")
        }
    }

    func run() throws {
        if validateEnvironment {
            try MainActor.assumeIsolated {
                do {
                    try SessionEnvironment.validate()
                } catch {
                    throw ValidationError("\(error)")
                }
            }
            print("nucomp session: the environment matches the session contract")
            return
        }
        let defaults = SessionConfiguration.defaults
        let configuration: SessionConfiguration
        do {
            configuration = try SessionConfiguration(
                outputScale: outputScale ?? defaults.outputScale,
                enableVulkanValidation: vulkanValidation,
                traceProtocol: traceProtocol,
                traceDrmDemand: traceDrmDemand,
                displayDevicePath: displayDevice ?? defaults.displayDevicePath,
                renderDevicePath: renderDevice ?? defaults.renderDevicePath,
                seat: seat ?? defaults.seat,
                wallpaperPath: wallpaper ?? defaults.wallpaperPath,
                xwaylandExecutablePath: xwayland ?? defaults.xwaylandExecutablePath)
        } catch {
            throw ValidationError("invalid session configuration: \(error)")
        }
        let directory = URL(fileURLWithPath: "/proc/self/exe")
            .resolvingSymlinksInPath().deletingLastPathComponent().path
        let options = SessionOptions(
            statusFile: statusFile,
            configuration: configuration,
            nativeShell: directory + "/NucleusShell", selectedShell: shell,
            compositor: compositor.isEmpty ? [directory + "/NucleusCompositor"] : compositor,
            startupTimeoutMilliseconds: startupTimeoutSeconds * 1_000)
        MainActor.assumeIsolated {
            runSession(options, executableDirectory: directory)
        }
    }
}
