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
    /// The builder image's layout, for container executions.
    public let imageLayout: LinuxImageLayout?

    public init(
        executable: FilePath,
        workspaceRoot: FilePath,
        imageLayout: LinuxImageLayout? = nil
    ) {
        self.executable = executable
        self.workspaceRoot = workspaceRoot
        self.imageLayout = imageLayout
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

/// How a runtime runs the commands of native Linux actions.
public enum NativeLinuxIsolation: Sendable {
    /// In the Linux role's build sandbox: the Collider CLI on linux-x86_64.
    case sandbox(BubblewrapSandbox)
    /// As they are, because the process itself runs inside the build's sandbox
    /// or container: the tools Collider runs there, such as the runtime
    /// publisher, the assembler, and the package qualifier.
    case enclosingBuild
}

/// The builder image's layout, rebuilt from the Linux host's own parts.
///
/// Recipes describe Linux work as container executions against the builder
/// image's layout: Swift at `/opt/swift`, Node and Bun under `/opt`, the
/// Android NDK at `/opt/android-ndk-r30`, the build entrypoint, and the image's
/// environment. On the linux-x86_64 role no image exists; the sandbox binds
/// the host's toolchains at those paths over its fresh root, so one execution
/// description runs in either place.
public struct LinuxImageLayout: Hashable, Sendable {
    public struct Bind: Hashable, Sendable {
        public let source: FilePath
        public let target: FilePath

        public init(source: FilePath, target: FilePath) {
            self.source = source
            self.target = target
        }
    }

    /// Host paths bound read-only at the image's paths.
    public let binds: [Bind]
    /// What the image's entrypoint runs: the checkout's own copy.
    public let entrypoint: FilePath
    /// The image's environment, beneath each execution's own.
    public let environment: [String: String]

    /// Where the image installs its entrypoint.
    public static let entrypointTarget: FilePath = "/opt/nucleus-build/bin/nucleus-build"

    public init(binds: [Bind], entrypoint: FilePath, environment: [String: String]) {
        self.binds = binds
        self.entrypoint = entrypoint
        self.environment = environment
    }
}

extension BubblewrapSandbox {
    /// The bubblewrap arguments that run a container execution against
    /// `layout` in place of an image.
    ///
    /// Input mounts bind read-only and every other mount writable, at their
    /// container targets; persistent workspaces bind their store directories.
    /// The host's `/opt` is not visible: only the layout's toolchains are. The
    /// network is unshared, as no container execution has any.
    public func arguments(
        for execution: OCIExecution,
        layout: LinuxImageLayout,
        exists: (FilePath) -> Bool
    ) -> [String] {
        var arguments: [String] = []
        for root in Self.hostRoots where root != "/opt" && exists(root) {
            arguments += ["--ro-bind", root.string, root.string]
        }
        for link in Self.mergedUsrLinks {
            arguments += ["--symlink", link.target, link.link.string]
        }
        arguments += ["--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp"]
        let environment = layout.environment.merging(execution.containerEnvironment) { $1 }
        if let home = environment["HOME"] {
            arguments += ["--tmpfs", home]
        }
        for bind in layout.binds where exists(bind.source) {
            arguments += ["--ro-bind", bind.source.string, bind.target.string]
        }
        arguments += [
            "--ro-bind", layout.entrypoint.string, LinuxImageLayout.entrypointTarget.string,
        ]
        for mount in execution.mounts {
            arguments += [
                mount.isReadOnly ? "--ro-bind" : "--bind",
                mount.source.string, mount.target,
            ]
        }
        for mount in execution.persistentWorkspaceMounts {
            arguments += [
                mount.access == .readOnly ? "--ro-bind" : "--bind",
                directory(for: mount.workspace).string, mount.target,
            ]
        }
        arguments += ["--clearenv"]
        for (name, value) in environment.sorted(by: { $0.key < $1.key }) {
            arguments += ["--setenv", name, value]
        }
        arguments += [
            "--unshare-all",
            "--hostname", execution.hostname,
            "--die-with-parent",
            "--chdir", execution.workingDirectory,
            "--",
            execution.imageEntrypointOverride ?? LinuxImageLayout.entrypointTarget.string,
        ]
        return arguments + execution.command
    }

    /// The directories a container execution's sandbox binds that the runtime
    /// creates first: its persistent workspaces.
    public func preparedDirectories(for execution: OCIExecution) -> [FilePath] {
        execution.persistentWorkspaceMounts.map { directory(for: $0.workspace) }
    }
}
