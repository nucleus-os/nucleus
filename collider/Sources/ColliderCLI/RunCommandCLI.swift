import ArgumentParser
import ColliderWorkspaceCommands

#if os(Linux)
import ColliderLinuxOperations
#endif

/// `collider run`. It is declared on every host, so the command tree and the
/// skill generated from it are the same everywhere; it launches a DRM
/// compositor session, which only Linux can do.
struct Run: ColliderWorkspaceCommand {
    var executionPolicy: CommandExecutionPolicy { .phase(executes: true) }
    static let configuration = CommandConfiguration(
        abstract: "Build, publish the development runtime, and launch a compositor session.",
        discussion: "Linux only: the session runs the DRM compositor on this machine's seat.")
    @OptionGroup var outputOptions: CommandOutputOptions
    @OptionGroup var options: RunOptions

    mutating func validate() throws {
        do {
            _ = try options.validated()
        } catch {
            throw ValidationError(String(describing: error))
        }
    }

    mutating func run(in context: WorkspaceContext) async throws {
        #if os(Linux)
        try await RunCommand(context: context).run(try options.validated())
        #else
        throw WorkspaceFailure.message(
            "collider run launches a DRM compositor session, which runs only on Linux")
        #endif
    }
}
