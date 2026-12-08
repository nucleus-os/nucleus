import ColliderCore
import Synchronization
import SystemPackage

/// The commands an action ran, in order.
public struct RecordedActionExecution: Sendable {
    public let commands: [CommandSpec]

    public init(commands: [CommandSpec]) {
        self.commands = commands
    }
}

public func recordActionExecution(
    _ action: AnyColliderAction?,
    files: ActionFileSystem = inertActionFileSystem(),
    commandResult: @escaping @Sendable (CommandSpec) async throws -> CommandResult = {
        _ in CommandResult(status: 0)
    }
) async throws -> RecordedActionExecution {
    let recording = Mutex<[CommandSpec]>([])
    guard let action else { return RecordedActionExecution(commands: []) }
    try await action.execute(
        in: ActionContext(
            files: files,
            cancellation: ActionCancellation {},
            logger: ActionLogger { _ in },
            commands: ActionCommandExecutor { command in
                recording.withLock { $0.append(command) }
                return try await commandResult(command)
            },
            downloads: ActionDownloader { _, _ in }))
    return RecordedActionExecution(commands: recording.withLock { $0 })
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
