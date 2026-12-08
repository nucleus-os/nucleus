import SystemPackage

/// One command a Linux action runs on the host at the real paths it names.
///
/// The Linux role executes like the macOS role: the host's toolchain at its
/// own paths, the action's inputs and outputs where they live. The runtime
/// runs each command in its own network namespace, so a build cannot fetch
/// what its identity does not name. Nothing else is isolated: the runner is
/// fresh, and the identity names every declared input.
public struct LinuxCommand: Hashable, Sendable {
    public let artifactTarget: ArtifactTarget
    /// The recorded host environment the command's output depends on: the
    /// toolchain, system packages, and NDK the role was set up with.
    public let environmentRecord: FilePath
    public let executable: CommandSpec.Executable
    public let arguments: [String]
    public let workingDirectory: FilePath
    /// The process's complete environment.
    public let environment: [String: String]
    /// Paths the command reads.
    public let inputs: [FilePath]
    /// Paths the command writes. Each is created as a directory before the
    /// command runs unless it is listed in ``fileOutputs``.
    public let outputs: [FilePath]
    /// Outputs that are files the command creates; their parents are created.
    public let fileOutputs: Set<FilePath>
    /// Directories the command keeps between runs, such as a build tree or a
    /// compiler cache. Each is ``PersistentWorkspaceDeclaration/directory(in:)``.
    public let workspaces: [LinuxCommandWorkspace]
    public let output: CommandSpec.Output

    public init(
        artifactTarget: ArtifactTarget,
        environmentRecord: FilePath,
        executable: CommandSpec.Executable,
        arguments: [String],
        workingDirectory: FilePath,
        environment: [String: String],
        inputs: [FilePath] = [],
        outputs: [FilePath] = [],
        fileOutputs: Set<FilePath> = [],
        workspaces: [LinuxCommandWorkspace] = [],
        output: CommandSpec.Output = .logged
    ) {
        self.artifactTarget = artifactTarget
        self.environmentRecord = environmentRecord
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.inputs = inputs
        self.outputs = outputs
        self.fileOutputs = fileOutputs
        self.workspaces = workspaces
        self.output = output
    }

    /// The command as the runtime executes it.
    public var commandSpec: CommandSpec {
        CommandSpec(
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            output: output)
    }

    /// What the command reads and writes, as its action declares it.
    public var requirements: ActionRequirements {
        LinuxCommandPipeline.requirements(of: [self])
    }

    /// The directories the runtime creates before the command runs.
    public var preparedDirectories: [FilePath] {
        outputs.map { fileOutputs.contains($0) ? $0.removingLastComponent() : $0 }
            + workspaces.map(\.directory)
    }
}

/// A persistent workspace and the directory it occupies in the store.
public struct LinuxCommandWorkspace: Hashable, Sendable {
    public let declaration: PersistentWorkspaceDeclaration
    public let directory: FilePath

    public init(_ declaration: PersistentWorkspaceDeclaration, in workspaceRoot: FilePath) {
        self.declaration = declaration
        self.directory = declaration.directory(in: workspaceRoot)
    }
}

extension PersistentWorkspaceDeclaration {
    /// Where this workspace lives: one directory per identity under the
    /// store's workspace root, so two actions that name one workspace share it.
    public func directory(in workspaceRoot: FilePath) -> FilePath {
        workspaceRoot.appending(identity.directoryName)
    }
}

public struct LinuxCommandIdentity: ColliderActionIdentity {
    public let command: LinuxCommand

    public init(_ command: LinuxCommand) {
        self.command = command
    }

    public func encode(into encoder: inout IdentityEncoder) {
        encoder.append(command.artifactTarget.operatingSystem.rawValue)
        encoder.append(command.artifactTarget.architecture.rawValue)
        encoder.appendOptional(command.artifactTarget.abi) { $0.append($1) }
        encoder.append(path: command.environmentRecord)
        switch command.executable {
        case .named(let name), .operationalNamed(let name):
            encoder.append("named")
            encoder.append(canonicalizingPathsIn: name)
        case .path(let path), .taskOutput(let path):
            encoder.append("path")
            encoder.append(path: path)
        case .artifact(let reference):
            encoder.append("artifact")
            encoder.append(path: reference.path)
        }
        encoder.appendSequence(command.arguments) { $0.append(argument: $1) }
        encoder.append(path: command.workingDirectory)
        encoder.appendSequence(command.environment.sorted { $0.key < $1.key }) {
            $0.append($1.key)
            $0.append(canonicalizingPathsIn: $1.value)
        }
        encoder.appendSequence(command.inputs) { $0.append(path: $1) }
        encoder.appendSequence(command.outputs) { $0.append(path: $1) }
        encoder.appendSequence(command.fileOutputs.sorted { $0.string < $1.string }) {
            $0.append(path: $1)
        }
        encoder.appendSequence(command.workspaces) {
            $0.append($1.declaration.identity.schedulingKey)
        }
    }
}

public enum LinuxCommandPipelineFailure: Error, CustomStringConvertible, Sendable {
    case empty
    case mixedArtifactTargets

    public var description: String {
        switch self {
        case .empty: "a Linux command pipeline must contain at least one command"
        case .mixedArtifactTargets:
            "all Linux commands in one action must produce the same artifact target"
        }
    }
}

/// Commands one action runs in order, each required to succeed.
public struct LinuxCommandPipeline: Sendable {
    public struct Identity: ColliderActionIdentity {
        public let commands: [LinuxCommand]

        public func encode(into encoder: inout IdentityEncoder) {
            encoder.appendSequence(commands) { LinuxCommandIdentity($1).encode(into: &$0) }
        }
    }

    public let commands: [LinuxCommand]
    public let identity: Identity
    public let requirements: ActionRequirements

    public init(_ commands: [LinuxCommand]) throws {
        guard let first = commands.first else { throw LinuxCommandPipelineFailure.empty }
        guard commands.allSatisfy({ $0.artifactTarget == first.artifactTarget }) else {
            throw LinuxCommandPipelineFailure.mixedArtifactTargets
        }
        self.commands = commands
        identity = Identity(commands: commands)
        requirements = Self.requirements(of: commands)
    }

    static func requirements(of commands: [LinuxCommand]) -> ActionRequirements {
        var effects: [ActionEffect] = []
        var workspaces: [ActionPersistentWorkspaceEffect] = []
        func add(_ effect: ActionEffect) {
            if !effects.contains(effect) { effects.append(effect) }
        }
        for command in commands {
            add(ActionEffect(.read, scope: .input(command.environmentRecord)))
            for input in command.inputs { add(ActionEffect(.read, scope: .input(input))) }
            for output in command.outputs { add(ActionEffect(.readWrite, scope: .output(output))) }
            for workspace in command.workspaces {
                let effect = ActionPersistentWorkspaceEffect(
                    workspace: workspace.declaration,
                    directory: workspace.directory)
                if !workspaces.contains(effect) { workspaces.append(effect) }
            }
        }
        return ActionRequirements(
            effects: effects,
            persistentWorkspaceEffects: workspaces,
            lane: .linuxBuild,
            executionPlatform: .linuxBuild,
            artifactTarget: commands.first?.artifactTarget)
    }

    public func execute(in context: ActionContext) async throws {
        for (index, command) in commands.enumerated() {
            try context.cancellation.check()
            try await context.run(command, reason: "Linux command \(index) failed")
        }
    }
}

extension ActionContext {
    /// Runs `command`, creating its output and workspace directories first.
    public func run(_ command: LinuxCommand, reason: String = "Linux command failed") async throws {
        let result = try await execute(command)
        try result.requireSuccess(reason: reason)
    }

    public func execute(_ command: LinuxCommand) async throws -> CommandResult {
        for directory in command.preparedDirectories {
            try files.createDirectory(directory)
        }
        return try await commands.execute(command.commandSpec)
    }
}
