import Foundation
import Glibc
import ConfigService
import ControlTransport
import ControlService
import BitmeadowDiagnostics
import IPCTransport
import LinuxReactor
import LinuxSessionC
import BitmeadowSessionProtocol

private enum SupervisorFailure: Error, CustomStringConvertible {
    case usage(String)
    case system(String, Int32)
    case channel(String)
    case childExited(SessionProcessRole, Int32)
    case readinessClosed(SessionProcessRole)
    case invalidReadiness(SessionProcessRole)
    case startupTimedOut(SessionProcessRole)
    case exitedRepeatedly(SessionProcessRole)
    /// The user quit the session.
    case ended
    /// The compositor closed its end of the shell attachment channel, which
    /// it does only by exiting.
    case compositorClosedAttachments
    case busExited
    case interrupted(Int32)

    /// Whether it says that the user quit the session.
    var endsSession: Bool {
        switch self {
        case .ended: true
        case .childExited(.compositor, let status): Self.endsSession(status)
        default: false
        }
    }

    /// Whether a compositor that exits with `status` says so.
    static func endsSession(_ status: Int32) -> Bool {
        status == SessionChildExit.sessionEnded || status == SessionChildExit.sessionCutShort
    }

    /// Whether the shell failed while starting: it exited, or closed or
    /// garbled its readiness channel.
    var isShellStartFailure: Bool {
        switch self {
        case .childExited(.shell, _), .readinessClosed(.shell), .invalidReadiness(.shell):
            true
        default:
            false
        }
    }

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
        case .ended:
            "the user quit the session"
        case .compositorClosedAttachments:
            "compositor closed its shell attachment channel"
        case .busExited:
            "the session bus exited"
        case .interrupted(let signal):
            "session received signal \(signal)"
        }
    }
}

/// What `nucomp session` runs: the children, their configuration, and how
/// long each may take to report readiness.
package struct SessionOptions {
    /// Where the latest milestone is recorded as text lines:
    /// `milestone=<name>`, `role=<name>`, and for a failure
    /// `reason=<description>`.
    package var statusFile: String?
    package var configuration: SessionConfiguration
    /// Only the installed native shell can recover a missing selection.
    package var nativeShell: String
    package var selectedShell: String?
    /// The compositor command and its arguments.
    package var compositor: [String]
    package var startupTimeoutMilliseconds: Int32 = 30_000

    package init(
        statusFile: String?, configuration: SessionConfiguration,
        nativeShell: String, selectedShell: String?,
        compositor: [String], startupTimeoutMilliseconds: Int32 = 30_000
    ) {
        self.statusFile = statusFile
        self.configuration = configuration
        self.nativeShell = nativeShell
        self.selectedShell = selectedShell
        self.compositor = compositor
        self.startupTimeoutMilliseconds = startupTimeoutMilliseconds
    }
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

    /// The child's exit status once it exits within `milliseconds`, or nil
    /// while it still runs.
    func awaitExit(withinMilliseconds milliseconds: Int32) -> Int32? {
        if let status = reap() { return status }
        var poll = pollfd(fd: exitDescriptor, events: Int16(POLLIN), revents: 0)
        _ = unsafe Glibc.poll(&poll, 1, milliseconds)
        return reap()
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

/// Writes the session's latest milestone to its status file, with the
/// session's cgroup once it has one.
struct SessionStatusPublisher {
    let path: String?
    var cgroup: String?

    func publish(_ message: SessionReadinessMessage) throws {
        guard let path else { return }
        var text = "milestone=\(message.milestone)\nrole=\(message.role)\n"
        if let cgroup { text += "cgroup=\(cgroup)\n" }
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

/// What the supervisor's main-actor wait returned.
private enum SupervisorEvent {
    case readable(LinuxPollResult)
    case exited(SupervisedChild, status: Int32)
    case interrupted(Int32)
    case deadline
}

@MainActor
/// The root of a Bitmeadow session: it starts the session bus, the compositor,
/// and the shell, publishes the configuration to the children and serves the
/// control socket, relaunches a child that exits, and stops everything on a
/// signal or a failure it cannot recover from.
package final class SessionSupervisor {
    /// A shell or compositor that exits again within this long of its last
    /// relaunch ends the session rather than relaunching in a loop.
    private static let relaunchWindowNanoseconds: UInt64 = 10_000_000_000
    /// How long a shell's failure waits for the compositor's exit it may be a
    /// consequence of: the compositor closes the shell's connections as it
    /// exits, a moment before the kernel reports the exit.
    private static let consequenceGraceMilliseconds: Int32 = 250
    /// How long a shell that lost its compositor waits on the compositor's
    /// exit before the supervisor treats the shell's exit as its own.
    private static let compositorLostGraceNanoseconds: UInt64 = 5_000_000_000
    private static let signalToken: UInt64 = 1
    /// How long clearing the displays may take, the seat's letting go of them
    /// included.
    private static let clearDisplayColorNanoseconds: UInt64 = 3_000_000_000
    private static let busToken: UInt64 = 1 << 59
    private static let readinessTokenBit: UInt64 = 1 << 62
    private static let childReadinessDescriptor: Int32 = 198
    private static let childConfigurationDescriptor: Int32 = 197
    private static let childConfigurationChannelDescriptor: Int32 = 196
    private static let renderServerControlDescriptor: Int32 = 195
    private static let shellControlCapabilityDescriptor: Int32 = 195
    private static let compositorShellPolicyAttachmentDescriptor: Int32 = 193
    private static let shellPolicyDescriptor: Int32 = 193
    private static let shellWaylandDescriptor: Int32 = 194

    private let arguments: SessionOptions
    private let environment: SessionEnvironment
    /// The session's cgroup, whose leaves hold the session's roles.
    private let cgroup: SessionCgroup
    private var bus: BusDaemon?
    private var accessibility: AccessibilityBus?
    private let statusPublisher: SessionStatusPublisher
    private let signalDescriptor: Int32
    private let reactor: LinuxHostReactor
    /// The session's configuration, which the supervisor publishes to the
    /// compositor and the shell and answers control requests from.
    private let configurationHost = SessionConfigurationHost()
    /// The session's control socket, bound once the runtime directory exists.
    private var controlHost: SessionControlHost?
    /// Starts the session's applications in units of their own.
    private let applications: ApplicationLauncher
    private var lastRelaunchNanoseconds: [SessionProcessRole: UInt64] = [:]
    private var nextChildSerial: UInt64 = 2

    /// Blocks the session's signals and opens the descriptor that reads them.
    /// Call before any thread starts, so every thread inherits the mask.
    init(
        options arguments: SessionOptions, environment: SessionEnvironment,
        cgroup: SessionCgroup, applications: ApplicationLauncher
    ) throws {
        self.arguments = arguments
        self.environment = environment
        self.cgroup = cgroup
        self.applications = applications
        statusPublisher = SessionStatusPublisher(
            path: arguments.statusFile, cgroup: cgroup.path)

        let descriptor = bitmeadow_session_create_signal_fd()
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

    /// Run the session until it ends; its exit status.
    package func run() async -> Int32 {
        let status = await supervise()
        cgroup.remove()
        reactor.shutdown()
        environment.removeRuntimeDirectory()
        return status
    }

    private func supervise() async -> Int32 {
        var children: [SupervisedChild] = []
        do {
            let bus = try BusDaemon(
                socket: "\(environment.runtimeDirectory)/bus",
                cgroup: cgroup.descriptor(.bus),
                configFile: ProcessInfo.processInfo.environment["BITMEADOW_DBUS_SESSION_CONFIG"])
            self.bus = bus
            guard unsafe setenv("DBUS_SESSION_BUS_ADDRESS", bus.address, 1) == 0 else {
                throw SupervisorFailure.system("exporting the session bus address", errno)
            }
            log("session bus ready pid=\(bus.processID)")
            let accessibility = try AccessibilityBus(
                runtimeDirectory: environment.runtimeDirectory,
                cgroup: cgroup.descriptor(.bus), sessionBus: bus.address)
            self.accessibility = accessibility
            log("accessibility bus ready pid=\(accessibility.daemon.processID)")
            let renderConfigurationPair = try SessionChannel.socketPair()
            let shellConfigurationPair = try SessionChannel.socketPair()
            let renderControlPair = try SessionChannel.socketPair()
            let elevatedPair = try SessionChannel.socketPair()
            let shellPolicyAttachmentPair = try SessionChannel.socketPair()
            let elevatedAuthority = dup(elevatedPair.0)
            let shellElevatedCapability = dup(elevatedPair.0)
            guard elevatedAuthority >= 0, shellElevatedCapability >= 0 else {
                throw SupervisorFailure.system(
                    "duplicating elevated control capability", errno)
            }
            defer { _ = close(elevatedAuthority) }
            _ = close(elevatedPair.1)
            configurationHost.attach(
                .renderServerSubscriber, descriptor: renderConfigurationPair.0)
            configurationHost.attach(.shellSubscriber, descriptor: shellConfigurationPair.0)
            var shellPolicyAttachments = ShellPolicyAttachmentChannel(
                owning: shellPolicyAttachmentPair.1)
            let controlHost = try SessionControlHost(
                socketDirectory: environment.runtimeDirectory,
                configuration: configurationHost,
                elevatedCapability: elevatedPair.0)
            self.controlHost = controlHost
            controlHost.attachCompositor(renderControlPair.0)
            controlHost.launcher = { [applications] launch, completion in
                applications.launch(launch, completion: completion)
            }

            var compositor = try spawn(
                role: .compositor,
                command: arguments.compositor,
                inheritedDescriptors: [
                    InheritedDescriptor(
                        source: renderConfigurationPair.1,
                        target: Self.childConfigurationChannelDescriptor,
                        argument:
                            ConfigurationClientChannel.descriptorArgument),
                    InheritedDescriptor(
                        source: renderControlPair.1,
                        target: Self.renderServerControlDescriptor,
                        argument:
                            CompositorControlChannel.descriptorArgument),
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
            applications.x11Display = compositorReady.x11Display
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
            children = [compositor, shell]
            var exit = try await waitForSessionExit(children)
            while true {
                do {
                    switch exit.role {
                    case .compositor:
                        guard !SupervisorFailure.endsSession(exit.status) else {
                            throw SupervisorFailure.ended
                        }
                        try noteRelaunch(of: .compositor)
                        log("render server exited; replacing owner")
                        // What the old compositor started, Xwayland and its
                        // helpers among them, ends with it.
                        cgroup.kill(.compositor)
                        // Replace the shell generation so its policy and
                        // configuration channels belong to the new render-server
                        // generation. Its Wayland connection is ordinary.
                        await terminate([shell])
                        children = []
                        let configPair = try SessionChannel.socketPair()
                        configurationHost.attach(
                            .renderServerSubscriber, descriptor: configPair.0)
                        let shellConfigPair = try SessionChannel.socketPair()
                        configurationHost.attach(
                            .shellSubscriber, descriptor: shellConfigPair.0)
                        let controlPair = try SessionChannel.socketPair()
                        controlHost.attachCompositor(controlPair.0)
                        let attachmentPair = try SessionChannel.socketPair()
                        shellPolicyAttachments = ShellPolicyAttachmentChannel(
                            owning: attachmentPair.1)
                        compositor = try spawn(
                            role: .compositor,
                            command: arguments.compositor
                                + (controlHost.sessionLocked
                                    ? [SessionConfiguration.sessionLockedArgument] : []),
                            inheritedDescriptors: [
                                InheritedDescriptor(
                                    source: configPair.1,
                                    target: Self.childConfigurationChannelDescriptor,
                                    argument:
                                        ConfigurationClientChannel
                                        .descriptorArgument),
                                InheritedDescriptor(
                                    source: controlPair.1,
                                    target: Self.renderServerControlDescriptor,
                                    argument:
                                        CompositorControlChannel
                                        .descriptorArgument),
                                InheritedDescriptor(
                                    source: attachmentPair.0,
                                    target:
                                        Self.compositorShellPolicyAttachmentDescriptor,
                                    argument:
                                        ShellPolicyAttachmentChannel
                                        .descriptorArgument),
                            ])
                        children = [compositor]
                        let ready = try await waitForReadiness(
                            compositor,
                            milestone: .compositorReady,
                            monitoring: children)
                        try statusPublisher.publish(ready)
                        applications.x11Display = ready.x11Display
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
                            compositor, shell,
                        ]
                        let shellReady = try await waitForReadiness(
                            shell,
                            milestone: .shellReady,
                            monitoring: children)
                        try statusPublisher.publish(shellReady)
                    case .shell:
                        try noteRelaunch(of: .shell)
                        log("shell exited; replacing shell process")
                        cgroup.kill(.shell)
                        let configPair = try SessionChannel.socketPair()
                        configurationHost.attach(.shellSubscriber, descriptor: configPair.0)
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
                            compositor, shell,
                        ]
                        let ready = try await waitForReadiness(
                            shell,
                            milestone: .shellReady,
                            monitoring: [
                                compositor, shell,
                            ])
                        try statusPublisher.publish(ready)
                    case .supervisor:
                        throw SupervisorFailure.childExited(
                            exit.role, exit.status)
                    }
                    children = [compositor, shell]
                    exit = try await waitForSessionExit(children)
                } catch let failure as SupervisorFailure where failure.isShellStartFailure {
                    // A shell starting against a compositor that exits fails
                    // because of it, often before the supervisor hears of the
                    // compositor's exit: that exit is the one the relaunch
                    // policy judges.
                    if let status = compositor.awaitExit(
                        withinMilliseconds: Self.consequenceGraceMilliseconds)
                    {
                        exit = UnexpectedSessionExit(role: .compositor, status: status)
                    } else if case .childExited(_, let status) = failure {
                        exit = UnexpectedSessionExit(role: .shell, status: status)
                    } else {
                        throw failure
                    }
                } catch SupervisorFailure.childExited(let role, let status)
                    where role == .compositor || role == .shell
                {
                    // A child exited while a relaunch was starting the session
                    // again; the relaunch policy handles it like any exit.
                    exit = UnexpectedSessionExit(role: role, status: status)
                } catch SupervisorFailure.compositorClosedAttachments {
                    // The compositor exited while the relaunch issued the
                    // shell its session: reap it and apply the same policy.
                    await terminate([compositor])
                    exit = UnexpectedSessionExit(
                        role: .compositor, status: compositor.reap() ?? 1)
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
        } catch let failure as SupervisorFailure where failure.endsSession {
            log("the user quit the session")
            try? statusPublisher.publish(
                SessionReadinessMessage(role: .supervisor, milestone: .terminating))
            await terminateSession(children)
            return 0
        } catch {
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

    private func failureReason(_ error: any Error) -> SessionFailureReason {
        guard let failure = error as? SupervisorFailure else {
            return .internalFailure
        }
        switch failure {
        case .exitedRepeatedly(.compositor):
            return .compositorExitedRepeatedly
        case .exitedRepeatedly(.shell):
            return .shellExitedRepeatedly
        case .childExited(.compositor, _), .compositorClosedAttachments:
            return .compositorExitedBeforeReady
        case .childExited(.shell, _):
            return .shellExitedBeforeReady
        case .readinessClosed(.compositor):
            return .compositorReadinessClosed
        case .readinessClosed(.shell):
            return .shellReadinessClosed
        case .invalidReadiness(.compositor):
            return .compositorReadinessInvalid
        case .invalidReadiness(.shell):
            return .shellReadinessInvalid
        case .startupTimedOut(.compositor):
            return .compositorStartupTimedOut
        case .startupTimedOut(.shell):
            return .shellStartupTimedOut
        case .busExited:
            return .sessionBusExited
        case .usage, .system, .channel, .ended, .interrupted,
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
            command: [arguments.selectedShell ?? arguments.nativeShell],
            inheritedDescriptors: [
                InheritedDescriptor(
                    source: configurationDescriptor,
                    target: Self.childConfigurationChannelDescriptor,
                    argument:
                        ConfigurationClientChannel.descriptorArgument),
                InheritedDescriptor(
                    source: elevatedDescriptor,
                    target: Self.shellControlCapabilityDescriptor,
                    argument:
                        "--bitmeadow-shell-control-capability-fd"),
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
            if case .systemCall(_, let code) = error as? IPCTransportError,
                code == EPIPE || code == ECONNRESET
            {
                throw SupervisorFailure.compositorClosedAttachments
            }
            throw error
        }
        _ = close(policy.0)
        _ = close(wayland[0])
        return IssuedShellSession(
            policy: policy.1,
            wayland: wayland[1])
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
        let leafDescriptor: Int32
        do {
            leafDescriptor = try cgroup.startDescriptor(SessionCgroup.Leaf(role))
        } catch {
            _ = close(pipeDescriptors.0)
            _ = close(pipeDescriptors.1)
            if let configurationPair {
                _ = close(configurationPair.0)
                _ = close(configurationPair.1)
            }
            inheritedDescriptors.forEach { _ = close($0.source) }
            throw error
        }
        defer { _ = close(leafDescriptor) }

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
                Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)) == 0,
            unsafe bitmeadow_session_spawnattr_setcgroup(&attributes, leafDescriptor) == 0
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
        var exitDescriptor: Int32 = -1
        func launch() -> Int32 {
            let storage: [UnsafeMutablePointer<CChar>?] =
                unsafe childArguments.map { unsafe strdup($0) } + [nil]
            defer { unsafe storage.forEach { unsafe free($0) } }
            return storage.withUnsafeBufferPointer { buffer in
                unsafe bitmeadow_session_pidfd_spawnp(
                    &exitDescriptor,
                    buffer[0]!,
                    &actions,
                    &attributes,
                    UnsafeMutablePointer(mutating: buffer.baseAddress!),
                    environ)
            }
        }
        var result = launch()
        // ENOENT created no child. The supervisor still owns the whole
        // descriptor set. Never hand a second shell a live generation.
        if result == ENOENT, role == .shell, childArguments[0] != arguments.nativeShell {
            log("selected shell missing; starting the installed native shell")
            childArguments[0] = arguments.nativeShell
            result = launch()
        }
        _ = close(pipeDescriptors.1)
        if let configurationPair { _ = close(configurationPair.0) }
        inheritedDescriptors.forEach { _ = close($0.source) }
        guard result == 0 else {
            _ = close(pipeDescriptors.0)
            if let configurationPair { _ = close(configurationPair.1) }
            throw SupervisorFailure.system(
                "launching \(childArguments[0])",
                Int32(result))
        }
        let processID = bitmeadow_session_pidfd_getpid(exitDescriptor)
        if let configurationPair {
            do {
                try SessionChannel.send(
                    arguments.configuration.encoded,
                    to: configurationPair.1)
            } catch {
                _ = close(configurationPair.1)
                _ = close(pipeDescriptors.0)
                _ = close(exitDescriptor)
                cgroup.kill(SessionCgroup.Leaf(role))
                while waitpid(processID, nil, 0) < 0, errno == EINTR {}
                throw error
            }
            _ = close(configurationPair.1)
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

    /// Wait on the main actor, serving the configuration and control hosts
    /// meanwhile, for
    /// the first of: a session signal,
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
        if let bus {
            interests.append(
                LinuxReactorInterest(
                    token: Self.busToken, fileDescriptor: bus.exitDescriptor,
                    events: Int16(POLLIN)))
        }
        while true {
            let now = Self.monotonicNanoseconds()
            if let deadline, now >= deadline { return .deadline }
            let hostInterests =
                configurationHost.interests + (controlHost?.interests ?? [])
                + [applications.interest()] + (accessibility?.interests() ?? [])
            let timeout = [
                deadline.map { $0 - now },
                configurationHost.wakeAfterNanoseconds,
                controlHost?.wakeAfterNanoseconds,
                applications.wakeAfterNanoseconds,
                accessibility?.wakeAfterNanoseconds,
            ].compactMap { $0 }.min()
            let batch: LinuxReactorBatch
            do {
                batch = try await reactor.wait(
                    interests: interests + hostInterests,
                    timeoutNanoseconds: timeout)
            } catch {
                throw SupervisorFailure.system("session wait: \(error)", EIO)
            }
            for event in batch.events {
                if !configurationHost.handle(event), !applications.handle(event),
                    accessibility?.handle(event) != true
                {
                    controlHost?.handle(event)
                }
            }
            if applications.wakeAfterNanoseconds == 0 { applications.expire() }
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
            if let bus, bus.reap() { throw SupervisorFailure.busExited }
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
                // A shell that lost its compositor exits as the compositor
                // does, often first: the compositor's exit is the one to act
                // on, once it lands. One still running after the grace closed
                // the shell's connection itself.
                if child.role == .shell, status == SessionChildExit.compositorLost,
                    let compositor = children.first(where: { $0.role == .compositor })
                {
                    let deadline = Self.monotonicNanoseconds() + Self.compositorLostGraceNanoseconds
                    waiting: while compositor.reap() == nil {
                        switch try await nextEvent(
                            readiness: nil, children: [compositor], deadline: deadline)
                        {
                        case .exited, .readable: continue
                        case .deadline: break waiting
                        case .interrupted(let signal): throw SupervisorFailure.interrupted(signal)
                        }
                    }
                    if let compositorStatus = compositor.reap() {
                        return UnexpectedSessionExit(role: .compositor, status: compositorStatus)
                    }
                }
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
            let signal = bitmeadow_session_consume_signal(signalDescriptor)
            guard signal >= 0 else { break }
            values.append(signal)
        }
        return values
    }

    /// Ask every child to terminate, wait up to a second for them to exit,
    /// then kill each child's leaf, with whatever the child started, and reap
    /// what remains.
    private func terminate(
        _ children: [SupervisedChild]
    ) async {
        for child in children where child.reap() == nil {
            _ = bitmeadow_session_pidfd_send_signal(child.exitDescriptor, SIGTERM)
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
        // A child may have exited during the grace period while something
        // it started ignored SIGTERM. Kill every child's leaf, not only the
        // children still running.
        for child in children {
            cgroup.kill(SessionCgroup.Leaf(child.role))
        }
        for child in remaining {
            child.reapBlocking()
        }
    }

    private func terminateSession(_ children: [SupervisedChild]) async {
        controlHost?.revokePublicAccess()
        // Applications end before the compositor they draw to.
        applications.stopAll()
        await terminate(children)
        await clearDisplayColor(after: children)
        accessibility?.terminate()
        bus?.terminate()
    }

    /// The kernel keeps the color programs of a compositor that died, which
    /// would color the login screen or console after the session. One that
    /// ended by itself cleared them.
    private func clearDisplayColor(after children: [SupervisedChild]) async {
        guard
            children.contains(where: {
                $0.role == .compositor
                    && ![0, SessionChildExit.sessionEnded].contains($0.exitStatus ?? 0)
            }),
            let executable = arguments.compositor.first,
            let child = try? spawn(
                role: .compositor,
                command: [executable, SessionConfiguration.clearDisplayColorArgument])
        else { return }
        let deadline = Self.monotonicNanoseconds() + Self.clearDisplayColorNanoseconds
        while child.reap() == nil {
            guard
                case .exited = try? await nextEvent(
                    readiness: nil, children: [child], deadline: deadline)
            else { break }
        }
        cgroup.kill(.compositor)
        child.reapBlocking()
    }

    private static func monotonicNanoseconds() -> UInt64 {
        var time = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(CLOCK_MONOTONIC, &time)
        return UInt64(time.tv_sec) * 1_000_000_000
            + UInt64(time.tv_nsec)
    }

    private func log(_ message: String) {
        BitmeadowLogger(subsystem: "session").info(message)
    }
}
