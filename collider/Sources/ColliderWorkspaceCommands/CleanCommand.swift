import ArgumentParser

struct Clean: ColliderWorkspaceCommand {
    static let configuration = CommandConfiguration(
        abstract: "Remove a component's graph-declared rebuildable storage.")

    @Argument(help: "Canonical component name or alias.")
    var component: String

    @Option(
        name: .customLong("storage"),
        help: "Remove only this declaration, by its declared storage identifier.")
    var storage: String?

    @Flag(help: "Print exact resolved removals without applying them.")
    var dryRun = false

    @OptionGroup var outputOptions: CommandOutputOptions

    var executionPolicy: CommandExecutionPolicy { .phase(executes: !dryRun) }

    mutating func run(in context: WorkspaceContext) async throws {
        let catalog = try await ComponentRegistry(context: context).componentCatalog()
        try await StorageCommands(context: context, catalog: catalog).clean(
            component: component,
            storage: storage,
            dryRun: dryRun)
    }
}
