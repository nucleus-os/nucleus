import Foundation
import Glibc
import NucleusDiagnostics
import NucleusLinuxReactor
import NucleusLinuxSessionC
import NucleusSessionProtocol

private enum SupervisorFailure: Error, CustomStringConvertible {
    case usage(String)
    case system(String, Int32)
    case channel(String)
    case childExited(SessionProcessRole, Int32)
    case readinessClosed(SessionProcessRole)
    case invalidReadiness(SessionProcessRole)
    case startupTimedOut(SessionProcessRole)
    case exitedRepeatedly(SessionProcessRole)
    case interrupted(Int32)

    var description: String {
        switch self {
        case .usage(let message): message
        case .system(let operation, let error):
            "\(operation) failed: errno \(error)"
        case .channel(let message):
            "session channel failed: \(message)"
        case .childExited(let role, let status):
            "\(role) exited before the session became ready (status \(status))"
        case .readinessClosed(let role):
            "\(role) closed its readiness channel without reporting readiness"
        case .invalidReadiness(let role):
            "\(role) sent an invalid readiness record"
        case .startupTimedOut(let role):
            "\(role) did not become ready before the startup deadline"
        case .exitedRepeatedly(let role):
            "\(role) exited again within its relaunch window"
        case .interrupted(let signal):
            "session received signal \(signal)"
        }
    }
}

private struct SupervisorArguments {
    var statusFile: String?
    var configuration: SessionConfiguration
    var configService: String
    var controlService: String
    var shell: String
    var compositor: [String]
    var startupTimeoutMilliseconds: Int32 = 30_000

    static func parse(_ arguments: [String]) throws -> SupervisorArguments {
        var statusFile: String?
        let defaults = SessionConfiguration.defaults
        var outputScale = defaults.outputScale
        var enableVulkanValidation = defaults.enableVulkanValidation
        var traceProtocol = defaults.traceProtocol
        var traceDrmDemand = defaults.traceDrmDemand
        var drmDevicePath = defaults.drmDevicePath
        var wallpaperPath = defaults.wallpaperPath
        var xwaylandExecutablePath = defaults.xwaylandExecutablePath
        func value(after index: Int) throws -> String {
            guard index + 1 < arguments.count else {
                throw SupervisorFailure.usage(Self.usage)
            }
            return arguments[index + 1]
        }
        var configService: String?
        var controlService: String?
        var shell: String?
        var startupTimeoutMilliseconds: Int32 = 30_000
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--status-file":
                guard index + 1 < arguments.count else {
                    throw SupervisorFailure.usage(Self.usage)
                }
                index += 1
                statusFile = arguments[index]
            case "--shell":
                guard index + 1 < arguments.count else {
                    throw SupervisorFailure.usage(Self.usage)
                }
                index += 1
                shell = arguments[index]
            case "--config-service":
                guard index + 1 < arguments.count else {
                    throw SupervisorFailure.usage(Self.usage)
                }
                index += 1
                configService = arguments[index]
            case "--control-service":
                guard index + 1 < arguments.count else {
                    throw SupervisorFailure.usage(Self.usage)
                }
                index += 1
                controlService = arguments[index]
            case "--output-scale":
                guard let scale = Double(try value(after: index)) else {
                    throw SupervisorFailure.usage("--output-scale must be a number")
                }
                outputScale = scale
                index += 1
            case "--vulkan-validation":
                enableVulkanValidation = true
            case "--trace-protocol":
                traceProtocol = true
            case "--trace-drm-demand":
                traceDrmDemand = true
            case "--drm-device":
                drmDevicePath = try value(after: index)
                index += 1
            case "--wallpaper":
                wallpaperPath = try value(after: index)
                index += 1
            case "--xwayland":
                xwaylandExecutablePath = try value(after: index)
                index += 1
            case "--startup-timeout-seconds":
                guard index + 1 < arguments.count,
                    let seconds = Int32(arguments[index + 1]),
                    seconds > 0,
                    seconds <= 600
                else {
                    throw SupervisorFailure.usage(
                        "--startup-timeout-seconds must be between 1 and 600")
                }
                index += 1
                startupTimeoutMilliseconds = seconds * 1_000
            case "--":
                let compositor = Array(arguments.dropFirst(index + 1))
                guard let configService, !configService.isEmpty,
                    let controlService, !controlService.isEmpty,
                    let shell, !shell.isEmpty, !compositor.isEmpty
                else {
                    throw SupervisorFailure.usage(Self.usage)
                }
                let configuration: SessionConfiguration
                do {
                    configuration = try SessionConfiguration(
                        outputScale: outputScale,
                        enableVulkanValidation: enableVulkanValidation,
                        traceProtocol: traceProtocol,
                        traceDrmDemand: traceDrmDemand,
                        drmDevicePath: drmDevicePath,
                        wallpaperPath: wallpaperPath,
                        xwaylandExecutablePath: xwaylandExecutablePath)
                } catch {
                    throw SupervisorFailure.usage(
                        "invalid session configuration: \(error)")
                }
                return SupervisorArguments(
                    statusFile: statusFile,
                    configuration: configuration,
                    configService: configService,
                    controlService: controlService,
                    shell: shell,
                    compositor: compositor,
                    startupTimeoutMilliseconds: startupTimeoutMilliseconds)
            case "-h", "--help":
                throw SupervisorFailure.usage(Self.usage)
            default:
                throw SupervisorFailure.usage(Self.usage)
            }
            index += 1
        }
        throw SupervisorFailure.usage(Self.usage)
    }

    static let usage = """
        usage: nucleus-session-supervisor [--status-file PATH] [SESSION OPTIONS] [--startup-timeout-seconds N] --config-service PATH --control-service PATH --shell PATH -- COMMAND [ARGS...]

        session options:
          --output-scale N
          --vulkan-validation  --trace-protocol  --trace-drm-demand
          --drm-device PATH  --wallpaper PATH  --xwayland PATH

        The status file holds the latest milestone as text lines:
          milestone=<name>, role=<name>, and for a failure reason=<description>.
        """
}

/// A child process and the pidfd that becomes readable when it exits. The
/// child owns the pidfd, and remembers its exit status once reaped.
private final class SupervisedChild {
    let role: SessionProcessRole
    let processID: pid_t
    let readinessDescriptor: Int32
    let exitDescriptor: Int32
    /// Unique among the session's children, so a descriptor number another
    /// child reuses never matches this child's reactor registration.
    let serial: UInt64
    private(set) var exitStatus: Int32?

    init(
        role: SessionProcessRole, processID: pid_t, readinessDescriptor: Int32,
        exitDescriptor: Int32, serial: UInt64
    ) {
        self.serial = serial
        self.role = role
        self.processID = processID
        self.readinessDescriptor = readinessDescriptor
        self.exitDescriptor = exitDescriptor
    }

    deinit { _ = close(exitDescriptor) }

    /// Reap the child if it has exited; its status, or nil while it runs.
    func reap() -> Int32? {
        if let exitStatus { return exitStatus }
        var waitStatus: Int32 = 0
        let waited = unsafe waitpid(processID, &waitStatus, WNOHANG)
        if waited == processID {
            exitStatus = Self.exitStatus(waitStatus)
        } else if waited < 0, errno == ECHILD {
            exitStatus = 0
        }
        return exitStatus
    }

    /// Block until the child exits, after it was killed.
    func reapBlocking() {
        guard exitStatus == nil else { return }
        var waitStatus: Int32 = 0
        while unsafe waitpid(processID, &waitStatus, 0) < 0, errno == EINTR {}
        exitStatus = Self.exitStatus(waitStatus)
    }

    private static func exitStatus(_ waitStatus: Int32) -> Int32 {
        let signal = waitStatus & 0x7f
        return signal == 0
            ? (waitStatus >> 8) & 0xff
            : 128 + signal
    }
}

private struct UnexpectedSessionExit {
    let role: SessionProcessRole
    let status: Int32
}

private struct SessionStatusPublisher {
    let path: String?

    func publish(_ message: SessionReadinessMessage) throws {
        guard let path else { return }
        var text = "milestone=\(message.milestone)\nrole=\(message.role)\n"
        if message.milestone == .failed {
            let reason =
                SessionFailureReason(rawValue: message.detail).map {
                    String(describing: $0)
                } ?? "unknown failure detail \(message.detail)"
            text += "reason=\(reason)\n"
        }
        try Data(text.utf8).write(
            to: URL(fileURLWithPath: path),
            options: .atomic)
    }
}

private final class SupervisorSessionRuntime {
    private let ownedDirectory: String?

    private init(ownedDirectory: String?) {
        self.ownedDirectory = ownedDirectory
    }

    static func prepare() throws -> SupervisorSessionRuntime {
        let environment = ProcessInfo.processInfo.environment
        if let supplied = environment["NUCLEUS_SESSION_RUNTIME_DIR"] {
            guard environment["XDG_RUNTIME_DIR"] == supplied else {
                throw SupervisorFailure.usage(
                    "NUCLEUS_SESSION_RUNTIME_DIR must equal XDG_RUNTIME_DIR")
            }
            return SupervisorSessionRuntime(ownedDirectory: nil)
        }

        guard let parent = environment["XDG_RUNTIME_DIR"],
            parent.hasPrefix("/"), !parent.isEmpty
        else {
            throw SupervisorFailure.usage(
                "XDG_RUNTIME_DIR is required")
        }
        let sessionID =
            environment["NUCLEUS_SESSION_ID"]
            ?? String(getpid())
        guard !sessionID.isEmpty, !sessionID.contains("/") else {
            throw SupervisorFailure.usage(
                "NUCLEUS_SESSION_ID must not contain '/'")
        }
        let directory = parent + "/nucleus-" + sessionID
        guard unsafe mkdir(directory, 0o700) == 0 else {
            throw SupervisorFailure.system(
                "creating the session runtime directory", errno)
        }
        guard unsafe setenv("XDG_RUNTIME_DIR", directory, 1) == 0,
            unsafe setenv(
                "NUCLEUS_SESSION_RUNTIME_DIR", directory, 1) == 0,
            unsafe setenv("NUCLEUS_SESSION_ID", sessionID, 1) == 0
        else {
            try? FileManager.default.removeItem(atPath: directory)
            throw SupervisorFailure.system(
                "exporting the session runtime directory", errno)
        }
        return SupervisorSessionRuntime(ownedDirectory: directory)
    }

    func removeOwnedDirectory() {
        guard let ownedDirectory else { return }
        try? FileManager.default.removeItem(atPath: ownedDirectory)
    }
}

/// What the supervisor's main-actor wait returned.
private enum SupervisorEvent {
    case readable(LinuxPollResult)
    case exited(SupervisedChild, status: Int32)
    case interrupted(Int32)
    case deadline
}

@MainActor
private final class SessionSupervisor {
    /// A shell or compositor that exits again within this long of its last
    /// relaunch ends the session rather than relaunching in a loop.
    private static let relaunchWindowNanoseconds: UInt64 = 10_000_000_000
    private static let signalToken: UInt64 = 1
    private static let readinessTokenBit: UInt64 = 1 << 62
    private static let childReadinessDescriptor: Int32 = 198
    private static let childConfigurationDescriptor: Int32 = 197
    private static let childConfigServiceDescriptor: Int32 = 196
    private static let serviceRenderServerDescriptor: Int32 = 196
    private static let serviceShellDescriptor: Int32 = 195
    private static let serviceControlDescriptor: Int32 = 194
    private static let controlServiceConfigDescriptor: Int32 = 196
    private static let controlServiceRenderDescriptor: Int32 = 195
    private static let controlServiceElevatedDescriptor: Int32 = 194
    private static let renderServerControlDescriptor: Int32 = 195
    private static let shellControlCapabilityDescriptor: Int32 = 195
    private static let serviceAttachmentDescriptor: Int32 = 193
    private static let compositorShellPolicyAttachmentDescriptor: Int32 = 193
    private static let shellPolicyDescriptor: Int32 = 193
    private static let shellWaylandDescriptor: Int32 = 194

    private let arguments: SupervisorArguments
    private let statusPublisher: SessionStatusPublisher
    private let signalDescriptor: Int32
    private let reactor: LinuxHostReactor
    private var controlSocketPath: String?
    private var lastRelaunchNanoseconds: [SessionProcessRole: UInt64] = [:]
    private var nextChildSerial: UInt64 = 2
    /// Whether the session completed its first startup; exits after it are
    /// judged by the relaunch bound.
    private var sessionReady = false

    /// Blocks the session's signals and opens the descriptor that reads them.
    /// Call before any thread starts, so every thread inherits the mask.
    init(arguments: SupervisorArguments) throws {
        self.arguments = arguments
        statusPublisher = SessionStatusPublisher(path: arguments.statusFile)

        let descriptor = nucleus_session_create_signal_fd()
        guard descriptor >= 0 else {
            throw SupervisorFailure.system("signalfd", errno)
        }
        do {
            reactor = try LinuxHostReactor(queueDepth: 64)
        } catch {
            _ = close(descriptor)
            throw SupervisorFailure.system("io_uring setup", ENOMEM)
        }
        signalDescriptor = descriptor
    }

    isolated deinit { _ = close(signalDescriptor) }

    func run() async -> Int32 {
        let status = await supervise()
        await reactor.shutdown()
        return status
    }

    private func supervise() async -> Int32 {
        var children: [SupervisedChild] = []
        do {
            let sessionRuntime = try SupervisorSessionRuntime.prepare()
            defer { sessionRuntime.removeOwnedDirectory() }
            if unsafe getenv("WAYLAND_DISPLAY") == nil {
                guard unsafe setenv("WAYLAND_DISPLAY", "wayland-0", 1) == 0
                else {
                    throw SupervisorFailure.system(
                        "selecting the session Wayland socket", errno)
                }
            }
            let renderConfigurationPair = try SessionChannel.socketPair()
            let shellConfigurationPair = try SessionChannel.socketPair()
            let controlConfigurationPair = try SessionChannel.socketPair()
            let renderControlPair = try SessionChannel.socketPair()
            let elevatedPair = try SessionChannel.socketPair()
            let configAttachmentPair = try SessionChannel.socketPair()
            let controlAttachmentPair = try SessionChannel.socketPair()
            let shellPolicyAttachmentPair = try SessionChannel.socketPair()
            let elevatedAuthority = dup(elevatedPair.0)
            let shellElevatedCapability = dup(elevatedPair.0)
            guard elevatedAuthority >= 0, shellElevatedCapability >= 0 else {
                throw SupervisorFailure.system(
                    "duplicating elevated control capability", errno)
            }
            defer { _ = close(elevatedAuthority) }
            _ = close(elevatedPair.1)
            var configAttachments = SupervisorAttachmentChannel(
                owning: configAttachmentPair.1)
            let controlAttachments = SupervisorAttachmentChannel(
                owning: controlAttachmentPair.1)
            var shellPolicyAttachments = ShellPolicyAttachmentChannel(
                owning: shellPolicyAttachmentPair.1)
            var configService = try spawn(
                role: .configService,
                command: [arguments.configService],
                inheritedDescriptors: [
                    InheritedDescriptor(
                        source: renderConfigurationPair.0,
                        target: Self.serviceRenderServerDescriptor,
                        argument: "--nucleus-render-server-config-fd"),
                    InheritedDescriptor(
                        source: shellConfigurationPair.0,
                        target: Self.serviceShellDescriptor,
                        argument: "--nucleus-shell-config-fd"),
                    InheritedDescriptor(
                        source: controlConfigurationPair.0,
                        target: Self.serviceControlDescriptor,
                        argument: "--nucleus-control-config-fd"),
                    InheritedDescriptor(
                        source: configAttachmentPair.0,
                        target: Self.serviceAttachmentDescriptor,
                        argument:
                            SupervisorAttachmentChannel.descriptorArgument),
                ],
                sendsSessionConfiguration: false)
            children.append(configService)
            let configReady = try await waitForReadiness(
                configService,
                milestone: .configServiceReady,
                monitoring: children)
            try statusPublisher.publish(configReady)
            log("configuration service ready pid=\(configService.processID)")

            let socketDirectory = try createControlSocketDirectory()
            controlSocketPath = socketDirectory + "/control.sock"
            let controlService = try spawn(
                role: .controlService,
                command: [
                    arguments.controlService,
                    "--nucleus-control-socket-directory",
                    socketDirectory,
                ],
                inheritedDescriptors: [
                    InheritedDescriptor(
                        source: controlConfigurationPair.1,
                        target: Self.controlServiceConfigDescriptor,
                        argument: "--nucleus-control-config-fd"),
                    InheritedDescriptor(
                        source: renderControlPair.0,
                        target: Self.controlServiceRenderDescriptor,
                        argument:
                            RenderServerControlChannel.descriptorArgument),
                    InheritedDescriptor(
                        source: elevatedPair.0,
                        target: Self.controlServiceElevatedDescriptor,
                        argument: "--nucleus-control-elevated-fd"),
                    InheritedDescriptor(
                        source: controlAttachmentPair.0,
                        target: Self.serviceAttachmentDescriptor,
                        argument:
                            SupervisorAttachmentChannel.descriptorArgument),
                ],
                sendsSessionConfiguration: false)
            children.append(controlService)
            let controlReady = try await waitForReadiness(
                controlService,
                milestone: .controlServiceReady,
                monitoring: children)
            try statusPublisher.publish(controlReady)
            log("control service ready pid=\(controlService.processID)")

            var compositor = try spawn(
                role: .compositor,
                command: arguments.compositor,
                inheritedDescriptors: [
                    InheritedDescriptor(
                        source: renderConfigurationPair.1,
                        target: Self.childConfigServiceDescriptor,
                        argument:
                            ConfigurationClientChannel.descriptorArgument),
                    InheritedDescriptor(
                        source: renderControlPair.1,
                        target: Self.renderServerControlDescriptor,
                        argument:
                            RenderServerControlChannel.descriptorArgument),
                    InheritedDescriptor(
                        source: shellPolicyAttachmentPair.0,
                        target:
                            Self.compositorShellPolicyAttachmentDescriptor,
                        argument:
                            ShellPolicyAttachmentChannel
                            .descriptorArgument),
                ])
            children.append(compositor)
            let compositorReady = try await waitForReadiness(
                compositor,
                milestone: .compositorReady,
                monitoring: children)
            try statusPublisher.publish(compositorReady)
            log("compositor ready pid=\(compositor.processID)")

            var shell = try spawnShell(
                configurationDescriptor: shellConfigurationPair.1,
                elevatedDescriptor: shellElevatedCapability,
                attachments: shellPolicyAttachments)
            children.append(shell)
            let shellReady = try await waitForReadiness(
                shell,
                milestone: .shellReady,
                monitoring: children)
            try statusPublisher.publish(shellReady)
            log("shell ready pid=\(shell.processID)")
            sessionReady = true
            while true {
                children = [configService, controlService, compositor, shell]
                let unexpectedExit = try await waitForSessionExit(children)
                switch unexpectedExit.role {
                case .controlService:
                    try statusPublisher.publish(
                        SessionReadinessMessage(
                            role: .supervisor,
                            milestone: .failed,
                            detail: SessionFailureReason
                                .controlServiceExitedAfterReady.rawValue))
                    revokePublicControlAccess()
                    await terminate([configService, compositor, shell])
                    return unexpectedExit.status == 0
                        ? 1 : unexpectedExit.status
                case .compositor:
                    try noteRelaunch(of: .compositor)
                    log("render server exited; replacing owner")
                    // Replace the shell generation so its policy and
                    // configuration channels belong to the new render-server
                    // generation. Its Wayland connection is ordinary.
                    await terminate([shell])
                    children = [configService, controlService]
                    let configPair = try SessionChannel.socketPair()
                    try configAttachments.send(
                        role: .renderServerConfigurationSubscriber,
                        descriptor: configPair.0)
                    _ = close(configPair.0)
                    let shellConfigPair = try SessionChannel.socketPair()
                    try configAttachments.send(
                        role: .shellConfigurationSubscriber,
                        descriptor: shellConfigPair.0)
                    _ = close(shellConfigPair.0)
                    let controlPair = try SessionChannel.socketPair()
                    try controlAttachments.send(
                        role: .renderServerControl,
                        descriptor: controlPair.0)
                    _ = close(controlPair.0)
                    let attachmentPair = try SessionChannel.socketPair()
                    shellPolicyAttachments = ShellPolicyAttachmentChannel(
                        owning: attachmentPair.1)
                    compositor = try spawn(
                        role: .compositor,
                        command: arguments.compositor,
                        inheritedDescriptors: [
                            InheritedDescriptor(
                                source: configPair.1,
                                target: Self.childConfigServiceDescriptor,
                                argument:
                                    ConfigurationClientChannel
                                    .descriptorArgument),
                            InheritedDescriptor(
                                source: controlPair.1,
                                target: Self.renderServerControlDescriptor,
                                argument:
                                    RenderServerControlChannel
                                    .descriptorArgument),
                            InheritedDescriptor(
                                source: attachmentPair.0,
                                target:
                                    Self.compositorShellPolicyAttachmentDescriptor,
                                argument:
                                    ShellPolicyAttachmentChannel
                                    .descriptorArgument),
                        ])
                    children = [configService, controlService, compositor]
                    let ready = try await waitForReadiness(
                        compositor,
                        milestone: .compositorReady,
                        monitoring: children)
                    try statusPublisher.publish(ready)
                    let capability = dup(elevatedAuthority)
                    guard capability >= 0 else {
                        throw SupervisorFailure.system(
                            "duplicating shell control capability", errno)
                    }
                    shell = try spawnShell(
                        configurationDescriptor: shellConfigPair.1,
                        elevatedDescriptor: capability,
                        attachments: shellPolicyAttachments)
                    children = [
                        configService, controlService, compositor, shell,
                    ]
                    let shellReady = try await waitForReadiness(
                        shell,
                        milestone: .shellReady,
                        monitoring: children)
                    try statusPublisher.publish(shellReady)
                case .shell:
                    try noteRelaunch(of: .shell)
                    log("shell exited; replacing shell process")
                    let configPair = try SessionChannel.socketPair()
                    try configAttachments.send(
                        role: .shellConfigurationSubscriber,
                        descriptor: configPair.0)
                    _ = close(configPair.0)
                    let capability = dup(elevatedAuthority)
                    guard capability >= 0 else {
                        throw SupervisorFailure.system(
                            "duplicating shell control capability", errno)
                    }
                    shell = try spawnShell(
                        configurationDescriptor: configPair.1,
                        elevatedDescriptor: capability,
                        attachments: shellPolicyAttachments)
                    children = [
                        configService, controlService, compositor, shell,
                    ]
                    let ready = try await waitForReadiness(
                        shell,
                        milestone: .shellReady,
                        monitoring: [
                            configService, controlService, compositor, shell,
                        ])
                    try statusPublisher.publish(ready)
                case .configService:
                    log(
                        "configuration service exited; replacing dependent "
                            + "owners")
                    await terminate([compositor, shell])
                    children = [controlService]
                    let renderConfigPair = try SessionChannel.socketPair()
                    let shellConfigPair = try SessionChannel.socketPair()
                    let controlConfigPair = try SessionChannel.socketPair()
                    let newAttachmentPair = try SessionChannel.socketPair()
                    configAttachments = SupervisorAttachmentChannel(
                        owning: newAttachmentPair.1)
                    configService = try spawn(
                        role: .configService,
                        command: [arguments.configService],
                        inheritedDescriptors: [
                            InheritedDescriptor(
                                source: renderConfigPair.0,
                                target:
                                    Self.serviceRenderServerDescriptor,
                                argument:
                                    "--nucleus-render-server-config-fd"),
                            InheritedDescriptor(
                                source: shellConfigPair.0,
                                target: Self.serviceShellDescriptor,
                                argument: "--nucleus-shell-config-fd"),
                            InheritedDescriptor(
                                source: controlConfigPair.0,
                                target: Self.serviceControlDescriptor,
                                argument: "--nucleus-control-config-fd"),
                            InheritedDescriptor(
                                source: newAttachmentPair.0,
                                target: Self.serviceAttachmentDescriptor,
                                argument:
                                    SupervisorAttachmentChannel
                                    .descriptorArgument),
                        ],
                        sendsSessionConfiguration: false)
                    children = [configService, controlService]
                    let configReady = try await waitForReadiness(
                        configService,
                        milestone: .configServiceReady,
                        monitoring: [configService, controlService])
                    try statusPublisher.publish(configReady)
                    try controlAttachments.send(
                        role: .configurationControl,
                        descriptor: controlConfigPair.1)
                    _ = close(controlConfigPair.1)

                    let renderControlPair =
                        try SessionChannel.socketPair()
                    try controlAttachments.send(
                        role: .renderServerControl,
                        descriptor: renderControlPair.0)
                    _ = close(renderControlPair.0)
                    let shellPolicyAttachmentPair =
                        try SessionChannel.socketPair()
                    shellPolicyAttachments = ShellPolicyAttachmentChannel(
                        owning: shellPolicyAttachmentPair.1)
                    compositor = try spawn(
                        role: .compositor,
                        command: arguments.compositor,
                        inheritedDescriptors: [
                            InheritedDescriptor(
                                source: renderConfigPair.1,
                                target: Self.childConfigServiceDescriptor,
                                argument:
                                    ConfigurationClientChannel
                                    .descriptorArgument),
                            InheritedDescriptor(
                                source: renderControlPair.1,
                                target: Self.renderServerControlDescriptor,
                                argument:
                                    RenderServerControlChannel
                                    .descriptorArgument),
                            InheritedDescriptor(
                                source: shellPolicyAttachmentPair.0,
                                target:
                                    Self.compositorShellPolicyAttachmentDescriptor,
                                argument:
                                    ShellPolicyAttachmentChannel
                                    .descriptorArgument),
                        ])
                    children = [
                        configService, controlService, compositor,
                    ]
                    let compositorReady = try await waitForReadiness(
                        compositor,
                        milestone: .compositorReady,
                        monitoring: [
                            configService, controlService, compositor,
                        ])
                    try statusPublisher.publish(compositorReady)

                    let capability = dup(elevatedAuthority)
                    guard capability >= 0 else {
                        throw SupervisorFailure.system(
                            "duplicating shell control capability", errno)
                    }
                    shell = try spawnShell(
                        configurationDescriptor: shellConfigPair.1,
                        elevatedDescriptor: capability,
                        attachments: shellPolicyAttachments)
                    children = [
                        configService, controlService, compositor, shell,
                    ]
                    let shellReady = try await waitForReadiness(
                        shell,
                        milestone: .shellReady,
                        monitoring: [
                            configService, controlService, compositor, shell,
                        ])
                    try statusPublisher.publish(shellReady)
                case .supervisor:
                    throw SupervisorFailure.childExited(
                        unexpectedExit.role, unexpectedExit.status)
                }
            }
        } catch SupervisorFailure.interrupted(let signal) {
            try? statusPublisher.publish(
                SessionReadinessMessage(
                    role: .supervisor,
                    milestone: .terminating,
                    detail: signal))
            await terminateSession(children)
            return 128 + signal
        } catch {
            let error = classify(error)
            log("\(error)")
            try? statusPublisher.publish(
                SessionReadinessMessage(
                    role: .supervisor,
                    milestone: .failed,
                    detail: failureReason(error).rawValue))
            await terminateSession(children)
            return 1
        }
    }

    /// Record a relaunch of `role`, or end the session when the last relaunch
    /// was within the relaunch window.
    private func noteRelaunch(of role: SessionProcessRole) throws {
        let now = Self.monotonicNanoseconds()
        if let last = lastRelaunchNanoseconds[role],
            now - last < Self.relaunchWindowNanoseconds
        {
            throw SupervisorFailure.exitedRepeatedly(role)
        }
        lastRelaunchNanoseconds[role] = now
    }

    /// A shell or compositor that exits again during the relaunch that
    /// replaced it, while the replacement session starts, exited within its
    /// relaunch window: the same failure as exiting after the relaunch.
    private func classify(_ error: any Error) -> any Error {
        guard sessionReady,
            case SupervisorFailure.childExited(let role, _) = error,
            role == .shell || role == .compositor,
            let last = lastRelaunchNanoseconds[role],
            Self.monotonicNanoseconds() - last < Self.relaunchWindowNanoseconds
        else { return error }
        return SupervisorFailure.exitedRepeatedly(role)
    }

    private func failureReason(_ error: any Error) -> SessionFailureReason {
        guard let failure = error as? SupervisorFailure else {
            return .internalFailure
        }
        switch failure {
        case .exitedRepeatedly(.compositor):
            return .compositorExitedRepeatedly
        case .exitedRepeatedly(.shell):
            return .shellExitedRepeatedly
        case .childExited(.compositor, _):
            return .compositorExitedBeforeReady
        case .childExited(.shell, _):
            return .shellExitedBeforeReady
        case .childExited(.configService, _):
            return .configServiceExitedBeforeReady
        case .childExited(.controlService, _):
            return .controlServiceExitedBeforeReady
        case .readinessClosed(.compositor):
            return .compositorReadinessClosed
        case .readinessClosed(.shell):
            return .shellReadinessClosed
        case .readinessClosed(.configService):
            return .configServiceReadinessClosed
        case .readinessClosed(.controlService):
            return .controlServiceReadinessClosed
        case .invalidReadiness(.compositor):
            return .compositorReadinessInvalid
        case .invalidReadiness(.shell):
            return .shellReadinessInvalid
        case .invalidReadiness(.configService):
            return .configServiceReadinessInvalid
        case .invalidReadiness(.controlService):
            return .controlServiceReadinessInvalid
        case .startupTimedOut(.compositor):
            return .compositorStartupTimedOut
        case .startupTimedOut(.shell):
            return .shellStartupTimedOut
        case .startupTimedOut(.configService):
            return .configServiceStartupTimedOut
        case .startupTimedOut(.controlService):
            return .controlServiceStartupTimedOut
        case .usage, .system, .channel, .interrupted,
            .childExited(.supervisor, _),
            .readinessClosed(.supervisor),
            .invalidReadiness(.supervisor),
            .startupTimedOut(.supervisor),
            .exitedRepeatedly:
            return .internalFailure
        }
    }

    private func spawnShell(
        configurationDescriptor: Int32,
        elevatedDescriptor: Int32,
        attachments: ShellPolicyAttachmentChannel
    ) throws -> SupervisedChild {
        let session = try issueShellSession(to: attachments)
        return try spawn(
            role: .shell,
            command: [arguments.shell],
            inheritedDescriptors: [
                InheritedDescriptor(
                    source: configurationDescriptor,
                    target: Self.childConfigServiceDescriptor,
                    argument:
                        ConfigurationClientChannel.descriptorArgument),
                InheritedDescriptor(
                    source: elevatedDescriptor,
                    target: Self.shellControlCapabilityDescriptor,
                    argument:
                        "--nucleus-shell-control-capability-fd"),
                InheritedDescriptor(
                    source: session.policy,
                    target: Self.shellPolicyDescriptor,
                    argument:
                        ShellPolicyChannel.descriptorArgument),
                InheritedDescriptor(
                    source: session.wayland,
                    target: Self.shellWaylandDescriptor,
                    argument:
                        ShellWaylandConnection.descriptorArgument),
            ])
    }

    private struct IssuedShellSession {
        let policy: Int32
        let wayland: Int32
    }

    private func issueShellSession(
        to attachments: ShellPolicyAttachmentChannel
    ) throws -> IssuedShellSession {
        let policy = try SessionChannel.socketPair()
        var wayland = [Int32](repeating: -1, count: 2)
        guard
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue),
                0,
                &wayland) == 0
        else {
            _ = close(policy.0)
            _ = close(policy.1)
            throw SupervisorFailure.system("creating shell Wayland connection", errno)
        }
        do {
            try attachments.send(
                policyDescriptor: policy.0,
                waylandDescriptor: wayland[0])
        } catch {
            _ = close(policy.0)
            _ = close(policy.1)
            _ = close(wayland[0])
            _ = close(wayland[1])
            throw error
        }
        _ = close(policy.0)
        _ = close(wayland[0])
        return IssuedShellSession(
            policy: policy.1,
            wayland: wayland[1])
    }

    private func createControlSocketDirectory() throws -> String {
        let environment = ProcessInfo.processInfo.environment
        guard let runtime = environment["XDG_RUNTIME_DIR"],
            runtime.hasPrefix("/"), !runtime.isEmpty
        else {
            throw SupervisorFailure.usage(
                "XDG_RUNTIME_DIR is required for the control service")
        }
        if environment["NUCLEUS_SESSION_RUNTIME_DIR"] == runtime {
            return runtime
        }
        let sessionID =
            environment["NUCLEUS_SESSION_ID"]
            ?? environment["WAYLAND_DISPLAY"]
            ?? "wayland-0"
        guard !sessionID.isEmpty, !sessionID.contains("/") else {
            throw SupervisorFailure.usage(
                "NUCLEUS_SESSION_ID must not contain '/'")
        }
        let nucleus = runtime + "/nucleus"
        let session = nucleus + "/" + sessionID
        for directory in [nucleus, session] {
            if unsafe mkdir(directory, 0o700) != 0, errno != EEXIST {
                throw SupervisorFailure.system(
                    "creating control socket directory", errno)
            }
            var metadata = stat()
            guard unsafe lstat(directory, &metadata) == 0,
                metadata.st_uid == geteuid(),
                metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                metadata.st_mode & 0o077 == 0
            else {
                throw SupervisorFailure.usage(
                    "control socket directory is not owner-only: \(directory)")
            }
        }
        return session
    }

    private struct InheritedDescriptor {
        let source: Int32
        let target: Int32
        let argument: String
    }

    private func spawn(
        role: SessionProcessRole,
        command: [String],
        inheritedDescriptors: [InheritedDescriptor] = [],
        sendsSessionConfiguration: Bool = true
    ) throws -> SupervisedChild {
        let pipeDescriptors: (Int32, Int32)
        do {
            pipeDescriptors = try SessionChannel.socketPair()
        } catch {
            throw SupervisorFailure.channel("\(error)")
        }
        let readDescriptor = pipeDescriptors.0
        let configurationPair: (Int32, Int32)?
        if sendsSessionConfiguration {
            do {
                configurationPair = try SessionChannel.socketPair()
            } catch {
                _ = close(pipeDescriptors.0)
                _ = close(pipeDescriptors.1)
                inheritedDescriptors.forEach { _ = close($0.source) }
                throw SupervisorFailure.channel("\(error)")
            }
        } else {
            configurationPair = nil
        }

        var actions = unsafe posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        guard unsafe posix_spawn_file_actions_init(&actions) == 0,
            unsafe posix_spawnattr_init(&attributes) == 0
        else {
            _ = close(pipeDescriptors.0)
            _ = close(pipeDescriptors.1)
            if let configurationPair {
                _ = close(configurationPair.0)
                _ = close(configurationPair.1)
            }
            inheritedDescriptors.forEach { _ = close($0.source) }
            throw SupervisorFailure.system("posix_spawn initialization", errno)
        }
        defer {
            unsafe posix_spawn_file_actions_destroy(&actions)
            unsafe posix_spawnattr_destroy(&attributes)
        }
        let duplicateResult = unsafe posix_spawn_file_actions_adddup2(
            &actions,
            pipeDescriptors.1,
            Self.childReadinessDescriptor)
        let closeReadResult = unsafe posix_spawn_file_actions_addclose(
            &actions,
            pipeDescriptors.0)
        let closeWriteResult = unsafe posix_spawn_file_actions_addclose(
            &actions,
            pipeDescriptors.1)
        let readinessActionsAdded =
            duplicateResult == 0
            && closeReadResult == 0
            && closeWriteResult == 0
        guard readinessActionsAdded,
            unsafe addDescriptorActions(
                &actions,
                configurationPair.map {
                    InheritedDescriptor(
                        source: $0.0,
                        target: Self.childConfigurationDescriptor,
                        argument: SessionConfiguration.descriptorArgument)
                },
                closingPeer: configurationPair?.1),
            inheritedDescriptors.allSatisfy({
                unsafe addDescriptorActions(
                    &actions, $0, closingPeer: nil)
            })
        else {
            _ = close(pipeDescriptors.0)
            _ = close(pipeDescriptors.1)
            if let configurationPair {
                _ = close(configurationPair.0)
                _ = close(configurationPair.1)
            }
            inheritedDescriptors.forEach { _ = close($0.source) }
            throw SupervisorFailure.system("child descriptor actions", errno)
        }

        var defaultSignals = sigset_t()
        var emptyMask = sigset_t()
        unsafe sigemptyset(&defaultSignals)
        unsafe sigemptyset(&emptyMask)
        for signal in [SIGCHLD, SIGINT, SIGQUIT, SIGTERM, SIGHUP, SIGPIPE] {
            unsafe sigaddset(&defaultSignals, signal)
        }
        guard
            unsafe posix_spawnattr_setsigdefault(
                &attributes,
                &defaultSignals) == 0,
            unsafe posix_spawnattr_setsigmask(&attributes, &emptyMask) == 0,
            unsafe posix_spawnattr_setflags(
                &attributes,
                Int16(
                    POSIX_SPAWN_SETSIGDEF
                        | POSIX_SPAWN_SETSIGMASK
                        | POSIX_SPAWN_SETPGROUP)) == 0,
            unsafe posix_spawnattr_setpgroup(&attributes, 0) == 0
        else {
            _ = close(pipeDescriptors.0)
            _ = close(pipeDescriptors.1)
            if let configurationPair {
                _ = close(configurationPair.0)
                _ = close(configurationPair.1)
            }
            inheritedDescriptors.forEach { _ = close($0.source) }
            throw SupervisorFailure.system("child signal attributes", errno)
        }

        var childArguments = [
            command[0],
            SessionProcessRole.argument,
            String(role.rawValue),
        ]
        childArguments += [
            SessionReadinessReporter.descriptorArgument,
            String(Self.childReadinessDescriptor),
        ]
        if configurationPair != nil {
            childArguments += [
                SessionConfiguration.descriptorArgument,
                String(Self.childConfigurationDescriptor),
            ]
        }
        for inherited in inheritedDescriptors {
            childArguments += [
                inherited.argument,
                String(inherited.target),
            ]
        }
        childArguments += command.dropFirst()
        let storage: [UnsafeMutablePointer<CChar>?] =
            unsafe childArguments.map { unsafe strdup($0) } + [nil]
        defer { unsafe storage.forEach { unsafe free($0) } }
        var processID = pid_t()
        let result = storage.withUnsafeBufferPointer { buffer in
            unsafe posix_spawnp(
                &processID,
                buffer[0]!,
                &actions,
                &attributes,
                UnsafeMutablePointer(mutating: buffer.baseAddress!),
                environ)
        }
        _ = close(pipeDescriptors.1)
        if let configurationPair { _ = close(configurationPair.0) }
        inheritedDescriptors.forEach { _ = close($0.source) }
        guard result == 0 else {
            _ = close(pipeDescriptors.0)
            if let configurationPair { _ = close(configurationPair.1) }
            throw SupervisorFailure.system(
                "launching \(command[0])",
                Int32(result))
        }
        if let configurationPair {
            do {
                try SessionChannel.send(
                    arguments.configuration.encoded,
                    to: configurationPair.1)
            } catch {
                _ = close(configurationPair.1)
                _ = close(pipeDescriptors.0)
                _ = kill(-processID, SIGKILL)
                while waitpid(processID, nil, 0) < 0, errno == EINTR {}
                throw error
            }
            _ = close(configurationPair.1)
        }
        let exitDescriptor = nucleus_session_pidfd_open(processID)
        guard exitDescriptor >= 0 else {
            let error = errno
            _ = close(readDescriptor)
            _ = kill(-processID, SIGKILL)
            while waitpid(processID, nil, 0) < 0, errno == EINTR {}
            throw SupervisorFailure.system("pidfd_open", error)
        }
        log("spawned \(role) pid=\(processID)")
        return SupervisedChild(
            role: role,
            processID: processID,
            readinessDescriptor: readDescriptor,
            exitDescriptor: exitDescriptor,
            serial: takeChildSerial())
    }

    private func addDescriptorActions(
        _ actions: inout posix_spawn_file_actions_t,
        _ inherited: InheritedDescriptor?,
        closingPeer: Int32?
    ) -> Bool {
        guard let inherited else { return true }
        guard
            unsafe posix_spawn_file_actions_adddup2(
                &actions, inherited.source, inherited.target) == 0,
            unsafe posix_spawn_file_actions_addclose(
                &actions, inherited.source) == 0
        else { return false }
        if let closingPeer {
            return unsafe posix_spawn_file_actions_addclose(
                &actions, closingPeer) == 0
        }
        return true
    }

    private func takeChildSerial() -> UInt64 {
        defer { nextChildSerial += 1 }
        return nextChildSerial
    }

    /// Wait on the main actor for the first of: a session signal,
    /// `readiness`'s channel holding a message, a child of `children`
    /// exiting, the channel closing, or `deadline` passing. A child that
    /// reported readiness and exited delivers its readiness first, as it was
    /// sent first. An exited child's pidfd stays readable, so an exit before
    /// the wait still ends it at once.
    private func nextEvent(
        readiness: SupervisedChild?,
        children: [SupervisedChild],
        deadline: UInt64?
    ) async throws -> SupervisorEvent {
        var interests = [
            LinuxReactorInterest(
                token: Self.signalToken, fileDescriptor: signalDescriptor,
                events: Int16(POLLIN))
        ]
        let readinessToken = readiness.map { $0.serial | Self.readinessTokenBit }
        if let readiness, let readinessToken {
            interests.append(
                LinuxReactorInterest(
                    token: readinessToken,
                    fileDescriptor: readiness.readinessDescriptor,
                    events: Int16(POLLIN)))
        }
        for child in children {
            interests.append(
                LinuxReactorInterest(
                    token: child.serial, fileDescriptor: child.exitDescriptor,
                    events: Int16(POLLIN)))
        }
        while true {
            let now = Self.monotonicNanoseconds()
            if let deadline, now >= deadline { return .deadline }
            let batch: LinuxReactorBatch
            do {
                batch = try await reactor.wait(
                    interests: interests,
                    timeoutNanoseconds: deadline.map { $0 - now })
            } catch {
                throw SupervisorFailure.system("session wait: \(error)", EIO)
            }
            if let signal = drainSignals().first(where: {
                $0 == SIGINT || $0 == SIGTERM || $0 == SIGHUP
            }) {
                return .interrupted(signal)
            }
            let readinessResult = batch.events.first { $0.token == readinessToken }.map {
                LinuxPollResult(returnedEvents: $0.returnedEvents)
            }
            if let readinessResult, readinessResult.isReadable {
                return .readable(readinessResult)
            }
            for child in children {
                if let status = child.reap() { return .exited(child, status: status) }
            }
            if let readinessResult { return .readable(readinessResult) }
            if batch.didReachDeadline, let deadline,
                Self.monotonicNanoseconds() >= deadline
            {
                return .deadline
            }
        }
    }

    private func waitForReadiness(
        _ child: SupervisedChild,
        milestone: SessionMilestone,
        monitoring children: [SupervisedChild]
    ) async throws -> SessionReadinessMessage {
        defer { _ = close(child.readinessDescriptor) }
        let deadline =
            Self.monotonicNanoseconds()
            + UInt64(arguments.startupTimeoutMilliseconds) * 1_000_000
        while true {
            switch try await nextEvent(
                readiness: child, children: children,
                deadline: deadline)
            {
            case .interrupted(let signal):
                throw SupervisorFailure.interrupted(signal)
            case .exited(let exited, let status):
                throw SupervisorFailure.childExited(exited.role, status)
            case .deadline:
                throw SupervisorFailure.startupTimedOut(child.role)
            case .readable(let result):
                if result.isReadable {
                    let bytes: [UInt8]
                    do {
                        bytes = try SessionChannel.receive(
                            from: child.readinessDescriptor,
                            maximumBytes: SessionReadinessMessage.encodedSize)
                    } catch {
                        throw SupervisorFailure.readinessClosed(child.role)
                    }
                    guard let message = SessionReadinessMessage(encoded: bytes),
                        message.role == child.role,
                        message.milestone == milestone
                    else {
                        throw SupervisorFailure.invalidReadiness(child.role)
                    }
                    return message
                }
                if result.isTerminal {
                    throw SupervisorFailure.readinessClosed(child.role)
                }
            }
        }
    }

    private func waitForSessionExit(
        _ children: [SupervisedChild]
    ) async throws -> UnexpectedSessionExit {
        while true {
            switch try await nextEvent(readiness: nil, children: children, deadline: nil) {
            case .exited(let child, let status):
                return UnexpectedSessionExit(role: child.role, status: status)
            case .interrupted(let signal):
                throw SupervisorFailure.interrupted(signal)
            case .readable, .deadline:
                continue
            }
        }
    }

    private func drainSignals() -> [Int32] {
        var values: [Int32] = []
        while true {
            let signal = nucleus_session_consume_signal(signalDescriptor)
            guard signal >= 0 else { break }
            values.append(signal)
        }
        return values
    }

    /// Ask every child's process group to terminate, wait up to a second for
    /// the roots to exit, then kill every group and reap what remains.
    private func terminate(
        _ children: [SupervisedChild]
    ) async {
        for child in children where child.reap() == nil {
            _ = kill(-child.processID, SIGTERM)
        }
        let deadline = Self.monotonicNanoseconds() + 1_000_000_000
        var remaining = children.filter { $0.reap() == nil }
        while !remaining.isEmpty {
            guard
                case .exited = try? await nextEvent(
                    readiness: nil, children: remaining, deadline: deadline)
            else { break }
            remaining = remaining.filter { $0.reap() == nil }
        }
        // A root may have exited during the grace period while a descendant
        // ignored SIGTERM. Kill every original process group, not only roots
        // still running.
        for child in children {
            _ = kill(-child.processID, SIGKILL)
        }
        for child in remaining {
            child.reapBlocking()
        }
    }

    private func terminateSession(_ children: [SupervisedChild]) async {
        revokePublicControlAccess()
        let control = children.filter { $0.role == .controlService }
        await terminate(children.filter { $0.role != .controlService })
        await terminate(control)
    }

    private func revokePublicControlAccess() {
        guard let controlSocketPath else { return }
        if unsafe unlink(controlSocketPath) != 0, errno != ENOENT {
            log("failed to revoke public control socket: errno \(errno)")
        }
    }

    private static func monotonicNanoseconds() -> UInt64 {
        var time = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(CLOCK_MONOTONIC, &time)
        return UInt64(time.tv_sec) * 1_000_000_000
            + UInt64(time.tv_nsec)
    }

    private func log(_ message: String) {
        NucleusLogger(subsystem: "session-supervisor").info(message)
    }
}

do {
    let arguments = try SupervisorArguments.parse(CommandLine.arguments)
    let supervisor = try SessionSupervisor(arguments: arguments)
    LinuxMainRunLoop.run { await supervisor.run() }
} catch SupervisorFailure.usage(let usage) {
    print(usage)
    exit(CommandLine.arguments.contains("--help") ? 0 : 64)
} catch {
    NucleusLogger(subsystem: "session-supervisor").error("\(error)")
    exit(1)
}
