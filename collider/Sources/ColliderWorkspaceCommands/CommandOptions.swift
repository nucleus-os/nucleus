import ArgumentParser
import ColliderCore
import ColliderRuntime
import Foundation
import SystemPackage

extension ConsoleOutputFormat: ExpressibleByArgument {}
extension ConsoleColorPolicy: ExpressibleByArgument {}
extension ConsoleProgressPolicy: ExpressibleByArgument {}
extension ConsoleProgressFormat: ExpressibleByArgument {}

package struct CommandOutputOptions: ParsableArguments, Sendable {
    @Option(help: "Output format.")
    package var format: ConsoleOutputFormat = .text

    @Option(help: "Color policy for human output.")
    package var color: ConsoleColorPolicy = .auto

    @Option(help: "Progress rendering policy.")
    package var progress: ConsoleProgressPolicy = .auto

    @Option(name: .customLong("progress-format"), help: "Progress stream format.")
    package var progressFormat: ConsoleProgressFormat?

    package init() {}
}

package struct RunIDArgument: ExpressibleByArgument, Equatable, Sendable {
    package let value: RunID

    package init?(argument: String) {
        guard !argument.isEmpty else { return nil }
        value = RunID(rawValue: argument)
    }
}

package struct TaskControlOptions: ParsableArguments {
    @OptionGroup package var outputOptions: CommandOutputOptions

    @Flag(help: "Print the resolved task graph without executing it.")
    package var dryRun = false

    @Flag(help: "Rebuild the selected tasks while reusing clean prerequisites.")
    package var rebuild = false

    @Flag(help: "Print each leaf command before executing it.")
    package var verbose = false

    @Flag(help: "Keep task output in the durable run log without streaming it.")
    package var quiet = false

    @Option(name: .customLong("run-id"), help: "Resume an interrupted run.")
    package var runID: RunIDArgument?

    @Option(
        name: .customLong("explain-identity"),
        help: "Print the identity components of tasks whose name contains this text.")
    package var explainIdentity: String?

    @Flag(
        name: .customLong("verify-reproduction"),
        help: "Produce beside the retained result and report whether it reproduces.")
    package var verifyReproduction = false

    package init() {}

    package mutating func validate() throws {
        guard !quiet || !verbose else {
            throw ValidationError("--quiet and --verbose are mutually exclusive")
        }
        guard explainIdentity == nil || dryRun else {
            throw ValidationError("--explain-identity requires --dry-run")
        }
        guard !verifyReproduction || !dryRun else {
            throw ValidationError("--verify-reproduction produces, so it cannot be a dry run")
        }
    }

    package var controls: TaskControls {
        TaskControls(
            dryRun: dryRun,
            rebuild: rebuild,
            verbose: verbose,
            quiet: quiet,
            format: outputOptions.format,
            explainIdentity: explainIdentity)
    }
}

package protocol ResumableRun {
    var requestedRunID: RunID? { get }
}

package protocol OutputConfiguredCommand {
    var outputOptions: CommandOutputOptions { get }
}

package protocol ColliderWorkspaceCommand: AsyncParsableCommand, OutputConfiguredCommand {
    var presentationKind: CommandPresentationKind { get }
    var recordsRun: Bool { get }
    var requiresExecutionAdmission: Bool { get }
    /// Whether this command must be the only verification on the host.
    ///
    /// Distinct again from admission. Admission says the host may execute one
    /// thing at a time; this says two verifications may not interleave over
    /// one build store even where each would be admitted. A command that
    /// plans without executing is not a verification: it produces no result
    /// for another to race, and it stays in the invoking account, which
    /// cannot take a builder-owned lock at all.
    var requiresExclusiveVerification: Bool { get }
    mutating func run(in context: WorkspaceContext) async throws
}

extension ColliderWorkspaceCommand {
    package var presentationKind: CommandPresentationKind { .phase }
    package var requiresExecutionAdmission: Bool { true }
    /// Inspections never write durable run history.
    package var recordsRun: Bool { requiresExecutionAdmission }
    /// Verifications declare this. Everything else builds, inspects, or
    /// provisions, and none of those serialize against a verification.
    package var requiresExclusiveVerification: Bool { false }

    package mutating func run() async throws {
        throw WorkspaceFailure.message(
            "Collider command execution requires application composition")
    }
}

package protocol ColliderInspectionCommand: ColliderWorkspaceCommand {}

extension ColliderInspectionCommand {
    package var presentationKind: CommandPresentationKind { .none }
    package var recordsRun: Bool { false }
    package var requiresExecutionAdmission: Bool { false }
}

package protocol TaskControlledCommand: ColliderWorkspaceCommand, ResumableRun {
    var taskOptions: TaskControlOptions { get set }
}

extension TaskControlledCommand {
    package var presentationKind: CommandPresentationKind { .taskGraph }
    package var requestedRunID: RunID? { taskOptions.runID?.value }
    package var outputOptions: CommandOutputOptions { taskOptions.outputOptions }
    package var requiresExecutionAdmission: Bool { !taskOptions.dryRun }

    /// Durable run history belongs to runs that execute.
    package var recordsRun: Bool { requiresExecutionAdmission }
}

package func requestedRunID(for command: any ParsableCommand) -> RunID? {
    (command as? any ResumableRun)?.requestedRunID
}
