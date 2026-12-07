import ColliderCore
import Foundation
import SystemPackage

/// The Linux role's build sandbox: every command of a native Linux action runs
/// in bubblewrap over the host's own toolchain and packages.
///
/// The sandbox sees the host's `/usr`, `/etc`, and `/opt` read-only over a
/// fresh root, a private `/tmp`, `/dev`, and `/proc`, and exactly the paths the
/// action's effects declare: read effects read-only and every other effect
/// writable. It shares no namespace with the host but the network, and that
/// only when the action declares network access. It runs as the invoking
/// account with no added capability.
public struct BubblewrapSandbox: Sendable {
    public struct Mount: Hashable, Sendable {
        public let source: FilePath
        public let target: FilePath
        public let writable: Bool

        public init(source: FilePath, target: FilePath, writable: Bool) {
            self.source = source
            self.target = target
            self.writable = writable
        }
    }

    /// The bubblewrap executable.
    public let executable: FilePath
    /// Where directory-backed persistent workspaces live in the store.
    public let workspaceRoot: FilePath

    public init(executable: FilePath, workspaceRoot: FilePath) {
        self.executable = executable
        self.workspaceRoot = workspaceRoot
    }

    /// The host directories every sandbox reads. Ubuntu merges `/bin`, `/sbin`,
    /// and the library directories into `/usr`, so those are links.
    public static let hostRoots: [FilePath] = ["/usr", "/etc", "/opt"]
    public static let mergedUsrLinks: [(link: FilePath, target: String)] = [
        ("/bin", "usr/bin"), ("/sbin", "usr/sbin"),
        ("/lib", "usr/lib"), ("/lib64", "usr/lib64"),
    ]

    /// Where a persistent workspace's directory lives: one directory per
    /// workspace identity, so two actions that name one workspace share it.
    public func directory(for workspace: PersistentWorkspaceDeclaration) -> FilePath {
        let digest = ArtifactDigest.sha256(Array(workspace.identity.schedulingKey.utf8))
        return workspaceRoot.appending(
            "\(workspace.identity.key)-\(digest.description.suffix(16))")
    }

    /// The mounts an action's requirements grant, in the order bubblewrap
    /// applies them: a parent before anything mounted inside it.
    ///
    /// An absent writable root is reached through its parent, which the
    /// runtime creates, because bubblewrap binds only existing paths and an
    /// output may be a file the command creates.
    public func mounts(
        for requirements: ActionRequirements,
        exists: (FilePath) -> Bool
    ) -> [Mount] {
        var mounts: [FilePath: Mount] = [:]
        func grant(_ path: FilePath, writable: Bool) {
            if let existing = mounts[path], existing.writable || !writable { return }
            mounts[path] = Mount(source: path, target: path, writable: writable)
        }
        for effect in requirements.effects {
            let root = effect.scope.root
            if effect.access == .read {
                if exists(root) { grant(root, writable: false) }
            } else if exists(root) {
                grant(root, writable: true)
            } else {
                grant(root.removingLastComponent(), writable: true)
            }
        }
        var ordered = mounts.values.sorted {
            $0.target.components.count < $1.target.components.count
                || ($0.target.components.count == $1.target.components.count
                    && $0.target.string < $1.target.string)
        }
        for effect in requirements.persistentWorkspaceEffects {
            ordered.append(
                Mount(
                    source: directory(for: effect.workspace),
                    target: FilePath(effect.target),
                    writable: effect.access == .readWrite))
        }
        return ordered
    }

    /// The directories the runtime creates before the sandbox starts.
    public func preparedDirectories(
        for requirements: ActionRequirements,
        exists: (FilePath) -> Bool
    ) -> [FilePath] {
        let absentParents = requirements.effects.compactMap { effect -> FilePath? in
            guard effect.access != .read, !exists(effect.scope.root) else { return nil }
            return effect.scope.root.removingLastComponent()
        }
        return absentParents
            + requirements.persistentWorkspaceEffects.map { directory(for: $0.workspace) }
    }

    /// The bubblewrap arguments that run `command` under `requirements`.
    public func arguments(
        for command: CommandSpec,
        requirements: ActionRequirements,
        exists: (FilePath) -> Bool
    ) -> [String] {
        var arguments: [String] = []
        for root in Self.hostRoots where exists(root) {
            arguments += ["--ro-bind", root.string, root.string]
        }
        for link in Self.mergedUsrLinks {
            arguments += ["--symlink", link.target, link.link.string]
        }
        arguments += ["--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp"]
        for mount in mounts(for: requirements, exists: exists) {
            arguments += [
                mount.writable ? "--bind" : "--ro-bind",
                mount.source.string, mount.target.string,
            ]
        }
        arguments += ["--unshare-all"]
        if requirements.networkAccess != .none {
            arguments += ["--share-net"]
        }
        arguments += [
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

    /// `command` run inside the sandbox.
    public func wrapping(
        _ command: CommandSpec,
        requirements: ActionRequirements,
        exists: (FilePath) -> Bool
    ) -> CommandSpec {
        CommandSpec(
            executable: .path(executable),
            arguments: arguments(for: command, requirements: requirements, exists: exists),
            workingDirectory: command.workingDirectory,
            environment: command.environment,
            input: command.input,
            output: command.output,
            timeoutNanoseconds: command.timeoutNanoseconds)
    }

    /// Whether an action executes in the sandbox: native Linux execution.
    public static func applies(to requirements: ActionRequirements) -> Bool {
        requirements.executionPlatform.environment == .native
            && requirements.executionPlatform.operatingSystem == .linux
    }
}
