import ColliderCore
import Synchronization
import SystemPackage

public struct RecordedActionExecution: Sendable {
    public let sandboxExecutions: [SandboxExecution]

    public init(sandboxExecutions: [SandboxExecution]) {
        self.sandboxExecutions = sandboxExecutions
    }
}

private struct ActionExecutionRecording: Sendable {
    var sandboxExecutions: [SandboxExecution] = []
}

public func recordActionExecution(
    _ action: AnyColliderAction?,
    files: ActionFileSystem = inertActionFileSystem(),
    commandResult: @escaping @Sendable (CommandSpec) async throws -> CommandResult = {
        _ in CommandResult(status: 0)
    },
    sandboxResult: @escaping @Sendable (SandboxExecution) async throws -> CommandResult = {
        _ in CommandResult(status: 0)
    }
) async throws -> RecordedActionExecution {
    let recording = Mutex(ActionExecutionRecording())
    guard let action else {
        return RecordedActionExecution(sandboxExecutions: [])
    }
    try await action.execute(
        in: ActionContext(
            files: files,
            cancellation: ActionCancellation {},
            logger: ActionLogger { _ in },
            commands: ActionCommandExecutor(execute: commandResult),
            downloads: ActionDownloader { _, _ in },
            sandbox: ActionSandboxExecutor(
                run: { execution in
                    recording.withLock {
                        $0.sandboxExecutions.append(execution)
                    }
                    return try await sandboxResult(execution)
                })))
    return recording.withLock {
        RecordedActionExecution(sandboxExecutions: $0.sandboxExecutions)
    }
}

public func recordSandboxActionExecution(
    _ action: AnyColliderAction?,
    files: ActionFileSystem = inertActionFileSystem(),
    commandResult: @escaping @Sendable (CommandSpec) async throws -> CommandResult = {
        _ in CommandResult(status: 0)
    },
    sandboxResult: @escaping @Sendable (SandboxExecution) async throws -> CommandResult = {
        _ in CommandResult(status: 0)
    }
) async throws -> RecordedActionExecution {
    guard let action else {
        return RecordedActionExecution(sandboxExecutions: [])
    }
    return try await recordActionExecution(
        action,
        files: files,
        commandResult: commandResult,
        sandboxResult: sandboxResult)
}

public func inertActionFileSystem() -> ActionFileSystem {
    ActionFileSystem(
        metadata: { _ in nil },
        metadataNoFollow: { _ in nil },
        contentsEqual: { _, _ in true },
        createDirectory: { _ in },
        copy: { _, _ in },
        remove: { _ in },
        listDirectory: { _ in [] },
        // An empty tree rather than an absent capability: an action that stages
        // what it finds should see nothing here, not fail on the lookup.
        listRecursively: { _ in [] },
        setPermissions: { _, _ in },
        write: { _, _ in })
}
