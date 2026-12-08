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

    @Option(
        name: .customLong("role-index"),
        help: "Write this role's task identities here when the run succeeds.")
    package var roleIndex: String?

    @Option(
        name: .customLong("other-role-index"),
        help: ArgumentHelp(
            "Run the tasks that consume the other role's products, fetched by its index.",
            discussion: "Repeat it to pass every index a partitioned role wrote."))
    package var otherRoleIndex: [String] = []

    @Option(
        name: .customLong("partition"),
        help: ArgumentHelp(
            "Run one part of this role: 'dependencies', or shard '<index>/<count>'.",
            discussion:
                "The dependencies part runs every task the role's leaves consume; "
                + "a shard runs its share of the leaves and fetches the rest."))
    package var partition: String?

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
        if let partition {
            guard RolePartition(partition) != nil else {
                throw ValidationError(
                    "--partition takes 'dependencies' or '<index>/<count>', not '\(partition)'")
            }
            guard otherRoleIndex.isEmpty else {
                throw ValidationError(
                    "the cross-role stage (--other-role-index) is never partitioned")
            }
        }
    }

    package var controls: TaskControls {
        TaskControls(
            dryRun: dryRun,
            rebuild: rebuild,
            verbose: verbose,
            quiet: quiet,
            format: outputOptions.format,
            explainIdentity: explainIdentity,
            roleIndex: roleIndex.map { FilePath($0) },
            otherRoleIndexes: otherRoleIndex.map { FilePath($0) },
            partition: partition.flatMap(RolePartition.init))
    }
}

package protocol OutputConfiguredCommand {
    var outputOptions: CommandOutputOptions { get }
}

/// How one invocation of a command presents itself, whether the host admits
/// it, whether it records a run, and which run it resumes. Each command states
/// its own; nothing is inferred from the protocols it conforms to.
package struct CommandExecutionPolicy: Equatable, Sendable {
    package enum Admission: Equatable, Sendable {
        /// Runs beside anything: it reads, or it plans without executing.
        case none
        /// Executes, one admitted command at a time on the host.
        case execution
        /// Executes, and no other verification may interleave over the store.
        case exclusiveVerification
    }

    package let presentation: CommandPresentationKind
    package let admission: Admission
    package let recordsRun: Bool
    package let resumedRun: RunID?

    package init(
        presentation: CommandPresentationKind,
        admission: Admission,
        recordsRun: Bool,
        resumedRun: RunID? = nil
    ) {
        self.presentation = presentation
        self.admission = admission
        self.recordsRun = recordsRun
        self.resumedRun = resumedRun
    }

    /// Reads state and writes nothing: no admission, no run record.
    package static let inspection = Self(
        presentation: .none, admission: .none, recordsRun: false)

    /// A host-side command reported in phases. One that executes is admitted
    /// and recorded; a dry run is neither.
    package static func phase(executes: Bool) -> Self {
        Self(
            presentation: .phase, admission: executes ? .execution : .none,
            recordsRun: executes)
    }

    /// A task-graph command. A dry run plans without admission or a record; an
    /// executing run is admitted, recorded, and resumes the run it names.
    package static func taskGraph(
        _ options: TaskControlOptions, verification: Bool = false
    ) -> Self {
        guard !options.dryRun else {
            return Self(presentation: .taskGraph, admission: .none, recordsRun: false)
        }
        return Self(
            presentation: .taskGraph,
            admission: verification ? .exclusiveVerification : .execution,
            recordsRun: true,
            resumedRun: options.runID?.value)
    }
}

package protocol ColliderWorkspaceCommand: AsyncParsableCommand, OutputConfiguredCommand {
    var executionPolicy: CommandExecutionPolicy { get }
    mutating func run(in context: WorkspaceContext) async throws
}

extension ColliderWorkspaceCommand {
    package var presentationKind: CommandPresentationKind { executionPolicy.presentation }
    package var recordsRun: Bool { executionPolicy.recordsRun }
    package var requiresExecutionAdmission: Bool { executionPolicy.admission != .none }
    package var requiresExclusiveVerification: Bool {
        executionPolicy.admission == .exclusiveVerification
    }

    package mutating func run() async throws {
        throw WorkspaceFailure.message(
            "Collider command execution requires application composition")
    }
}

package protocol TaskControlledCommand: ColliderWorkspaceCommand {
    var taskOptions: TaskControlOptions { get set }
}

extension TaskControlledCommand {
    package var outputOptions: CommandOutputOptions { taskOptions.outputOptions }
}
