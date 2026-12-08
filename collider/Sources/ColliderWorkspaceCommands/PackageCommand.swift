import ArgumentParser
import ColliderCore
import SystemPackage

package struct PackageArtifacts: AsyncParsableCommand {
    package static let configuration = CommandConfiguration(
        commandName: "package",
        abstract: "Assemble native Nucleus distribution packages.",
        subcommands: [PackageLinuxRuntime.self, PackageSDK.self])

    package init() {}
}

private struct PackageLinuxRuntime: TaskControlledCommand {
    var executionPolicy: CommandExecutionPolicy { .taskGraph(taskOptions) }
    static let configuration = CommandConfiguration(
        commandName: "linux-runtime",
        abstract: "Assemble the complete Linux runtime package cohort.")

    @OptionGroup var taskOptions: TaskControlOptions

    mutating func run(in context: WorkspaceContext) async throws {
        try await ComponentRegistry(context: context).packageLinuxRuntime(
            controls: taskOptions.controls)
    }
}

private struct PackageSDK: TaskControlledCommand {
    var executionPolicy: CommandExecutionPolicy { .taskGraph(taskOptions) }
    static let configuration = CommandConfiguration(
        commandName: "sdk",
        abstract: "Assemble the SDK release bundle and copy it out of the build store.")

    @OptionGroup var taskOptions: TaskControlOptions
    @Option(help: "The directory to create with the release bundle.")
    var output: String

    mutating func run(in context: WorkspaceContext) async throws {
        try await ComponentRegistry(context: context).packageSDK(
            output: resolveWorkspacePath(output, relativeTo: context.root),
            controls: taskOptions.controls)
    }
}
