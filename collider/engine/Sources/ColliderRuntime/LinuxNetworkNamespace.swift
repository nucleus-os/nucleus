import ColliderCore
import SystemPackage

/// Runs each command of a Linux action in its own network namespace.
///
/// Linux actions run on the host at their real paths, as macOS actions do.
/// The one isolation kept is the network: a command that declares no network
/// access cannot reach one, so a build cannot fetch what its identity does not
/// name, and the product store, which every runner and developer trusts,
/// cannot receive an output that depends on an undeclared download. Downloads
/// are host-side, digest-pinned tasks.
///
/// bubblewrap creates the namespace unprivileged. The filesystem is the
/// host's, bound whole.
public struct LinuxNetworkNamespace: Sendable {
    public let executable: FilePath

    public init(executable: FilePath = "/usr/bin/bwrap") {
        self.executable = executable
    }

    /// Whether an action's commands run in a namespace: native Linux
    /// execution that declares no network access. A portable action runs on
    /// this host.
    public static func applies(to requirements: ActionRequirements) -> Bool {
        (requirements.executionPlatform?.operatingSystem ?? RunnerPlatform.current.operatingSystem)
            == .linux
            && requirements.networkAccess == .none
    }

    /// The bubblewrap arguments that run `command` without a network.
    public func arguments(for command: CommandSpec) -> [String] {
        var arguments = [
            "--dev-bind", "/", "/",
            "--unshare-net",
            "--die-with-parent",
            "--chdir", command.workingDirectory.string,
            "--",
        ]
        switch command.executable {
        case .named(let name), .operationalNamed(let name):
            arguments.append(name)
        case .path(let path), .taskOutput(let path):
            arguments.append(path.string)
        case .artifact(let reference):
            arguments.append(reference.path.string)
        }
        return arguments + command.arguments
    }

    /// `command` run in a network namespace.
    public func wrapping(_ command: CommandSpec, requirements: ActionRequirements) -> CommandSpec {
        CommandSpec(
            executable: .path(executable),
            arguments: arguments(for: command),
            workingDirectory: command.workingDirectory,
            environment: command.environment,
            input: command.input,
            output: command.output,
            timeoutNanoseconds: command.timeoutNanoseconds)
    }
}
