import ArgumentParser
import ColliderCore
import ColliderRuntime
import Foundation
import SystemPackage

struct Bootstrap: TaskControlledCommand {
    var executionPolicy: CommandExecutionPolicy { .taskGraph(taskOptions) }
    @OptionGroup var taskOptions: TaskControlOptions
    @Argument(help: "all, runtime, cef, or a component name.")
    var component: String?

    mutating func run(in context: WorkspaceContext) async throws {
        try await ComponentRegistry(context: context).bootstrap(
            selection: component, controls: taskOptions.controls)
    }
}
