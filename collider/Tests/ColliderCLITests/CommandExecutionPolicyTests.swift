import ColliderCore
import Testing

@testable import ColliderCLI
@testable import ColliderWorkspaceCommands

private typealias Policy = CommandExecutionPolicy

private struct PolicyRow: CustomTestStringConvertible, Sendable {
    let arguments: [String]
    let policy: Policy
    var testDescription: String { arguments.joined(separator: " ") }
}

private let resumed = RunID(rawValue: "run-policy-table")

private func taskGraph(_ admission: Policy.Admission, resumed run: RunID? = nil) -> Policy {
    Policy(presentation: .taskGraph, admission: admission, recordsRun: true, resumedRun: run)
}

private let planning = Policy(presentation: .taskGraph, admission: .none, recordsRun: false)
private let phaseExecuting = Policy(presentation: .phase, admission: .execution, recordsRun: true)
private let phaseReading = Policy(presentation: .phase, admission: .none, recordsRun: false)

/// Every command, as an ordinary, dry-run, and resumed invocation.
private let rows: [PolicyRow] = {
    let builds = [["bootstrap"], ["build"], ["generate", "vulkan"], ["package", "linux-runtime"]]
    let verifications = [
        ["test"], ["verify", "all"], ["check", "sanitizers"], ["check", "protected-main-source"],
        ["benchmark"],
    ]
    var rows: [PolicyRow] = []
    for (paths, admission) in [
        (builds, Policy.Admission.execution), (verifications, .exclusiveVerification),
    ] {
        for path in paths {
            rows += [
                PolicyRow(arguments: path, policy: taskGraph(admission)),
                PolicyRow(arguments: path + ["--dry-run"], policy: planning),
                PolicyRow(
                    arguments: path + ["--run-id", resumed.rawValue],
                    policy: taskGraph(admission, resumed: resumed)),
            ]
        }
    }
    for path in [
        ["status"], ["logs", "list"], ["logs", "path"], ["logs", "tail"], ["runs", "list"],
        ["runs", "show"], ["tasks"], ["graph", "build", "all"], ["adopt", "vulkan"],
    ] {
        rows.append(PolicyRow(arguments: path, policy: .inspection))
    }
    rows += [
        PolicyRow(arguments: ["cache", "status"], policy: phaseReading),
        PolicyRow(arguments: ["doctor"], policy: phaseReading),
        PolicyRow(arguments: ["cache", "prune"], policy: phaseExecuting),
        PolicyRow(arguments: ["cache", "prune", "--dry-run"], policy: phaseReading),
        PolicyRow(arguments: ["clean", "core"], policy: phaseExecuting),
        PolicyRow(arguments: ["clean", "core", "--dry-run"], policy: phaseReading),
    ]
    return rows
}()

@Test(arguments: rows)
private func eachCommandDeclaresItsPolicy(_ row: PolicyRow) throws {
    let parsed = try ColliderCommand.parseAsRoot(row.arguments)
    let command = try #require(parsed as? any ColliderWorkspaceCommand)
    #expect(command.executionPolicy == row.policy)
}

@Test(arguments: rows.filter { $0.policy.presentation == .none })
private func inspectionNeverRecordsARun(_ row: PolicyRow) throws {
    let parsed = try ColliderCommand.parseAsRoot(row.arguments)
    let command = try #require(parsed as? any ColliderWorkspaceCommand)
    #expect(!command.executionPolicy.recordsRun)
    #expect(command.executionPolicy.admission == .none)
}
