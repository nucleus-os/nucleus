import ArgumentParser
import ColliderCore
import ColliderRuntime
import ColliderWorkspaceCommands
import Foundation
import SystemPackage

struct Run: ColliderWorkspaceCommand {
    var executionPolicy: CommandExecutionPolicy { .phase(executes: true) }
    static let configuration = CommandConfiguration(
        abstract: "Build, publish the development runtime, and launch a compositor session.")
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
        try await RunCommand(context: context).run(
            try options.validated())
    }

}
