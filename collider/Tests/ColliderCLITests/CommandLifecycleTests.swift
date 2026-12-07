import ColliderCore
import ColliderPersistence
import ColliderRuntime
import Foundation
import SystemPackage
import Testing

@testable import ColliderCLI
@testable import ColliderWorkspaceCommands

@Test
func commandFailuresPreserveRunFinalizationSemantics() {
    let runID = RunID(rawValue: "fixture")

    #expect(
        commandFailureStatus(
            WorkspaceFailure.message("failed"),
            wasInterrupted: false) == .failed)
    #expect(
        commandFailureStatus(
            WorkspaceFailure.message("signal"),
            wasInterrupted: true) == .interrupted)
    #expect(
        commandFailureStatus(
            CancellationError(),
            wasInterrupted: false) == .interrupted)
    #expect(
        commandFailureStatus(
            RunRegistryFailure.resumptionIdentityChanged(runID),
            wasInterrupted: false) == .interrupted)
}

@Test
func interruptedCommandsReturnTheConventionalSignalExitStatus() {
    #expect(
        commandExitCode(status: .interrupted, interruptionSignal: 2).rawValue
            == 130)
    #expect(
        commandExitCode(status: .interrupted, interruptionSignal: 15).rawValue
            == 143)
    #expect(
        commandExitCode(status: .failed, interruptionSignal: nil)
            == .failure)
    #expect(
        commandExitCode(status: .superseded, interruptionSignal: nil)
            == .failure)
}

@Test
func aSupersededRunNamesTheSourceThatMoved() {
    let failure = SupersededSourceFailure(closures: [
        PlannedSourceClosure(
            paths: [FilePath("/checkout/core/swift-core")],
            digest: ArtifactDigest(bytes: [1])),
        PlannedSourceClosure(
            paths: [
                FilePath("/checkout/react-native/platform"),
                FilePath("/checkout/react-native/native"),
            ],
            digest: ArtifactDigest(bytes: [2])),
    ])

    // A closure of one path says which path changed. A closure of several
    // says only that something inside it did, because that is what a whole
    // closure hashing differently establishes.
    #expect(failure.description.contains("changed: /checkout/core/swift-core"))
    #expect(
        failure.description.contains(
            "changed within: /checkout/react-native/platform, "
                + "/checkout/react-native/native"))
}

@Test
func everyRecordedCommandFailureNamesItsDurableLog() {
    let fallback = recordedExecutionFailure(
        WorkspaceFailure.message("planning failed"),
        runLogPath: "/runs/fixture/run.log")
    #expect(fallback.logPath == "/runs/fixture/run.log")

    let stage = recordedExecutionFailure(
        ExecutionFailure(
            task: TaskID(rawValue: "fixture.build"),
            logPath: "/runs/fixture/stages/fixture-build.log",
            reason: "build failed"),
        runLogPath: "/runs/fixture/run.log")
    #expect(stage.logPath == "/runs/fixture/stages/fixture-build.log")
}

@Test
func interruptedCommandsDoNotRenderCancellationAsFailure() {
    #expect(
        reportedExecutionFailures(
            CancellationError(),
            status: .interrupted,
            runLogPath: "/runs/fixture/run.log"
        ).isEmpty)
    #expect(
        reportedExecutionFailures(
            WorkspaceFailure.message("failed"),
            status: .failed,
            runLogPath: "/runs/fixture/run.log"
        ).map(\.logPath)
            == ["/runs/fixture/run.log"])
}

@Test
func aRunFailureReportsEachFailedTask() {
    let first = ExecutionFailure(
        task: TaskID(rawValue: "fixture.first"),
        logPath: "/runs/fixture/stages/first.log", reason: "first failed")
    let second = ExecutionFailure(task: TaskID(rawValue: "fixture.second"), reason: "second failed")
    let reported = reportedExecutionFailures(
        RunFailure(failures: [first, second], blocked: [:]),
        status: .failed,
        runLogPath: "/runs/fixture/run.log")
    #expect(reported.map(\.task) == [first.task, second.task])
    #expect(
        reported.map(\.logPath)
            == ["/runs/fixture/stages/first.log", "/runs/fixture/run.log"])
}

@Test
func executableRequiresTheWorkspaceLauncher() throws {
    #expect(throws: (any Error).self) {
        try validateColliderEntrypoint(environment: [:])
    }
    try validateColliderEntrypoint(
        environment: ["COLLIDER_ENTRYPOINT": "workspace-launcher"])
    try validateColliderEntrypoint(
        environment: ["COLLIDER_ENTRYPOINT": "setup-bootstrap"])
}

@Test
func rootGrammarRejectsEveryReplacedNamespace() {
    for arguments in [
        ["toolchain", "status"],
        ["swift-sdk", "rebuild"],
        ["swift-sdk", "status"],
        ["android", "build"],
        ["android", "native"],
        ["android", "verify"],
        ["generate", "vulkan", "vulkan"],
        ["sanitize"],
    ] {
        #expect(throws: (any Error).self) {
            try ColliderCommand.parseAsRoot(arguments)
        }
    }
}

@Test
func everyRetiredOperationHasOneNormalizedSpelling() throws {
    let replacements = [
        ["build", "swift-sdk", "--rebuild"],
        ["status", "swift-sdk"],
        ["build", "android"],
        ["build", "android-native"],
        ["test", "android"],
        ["check", "protected-main-source"],
        ["doctor", "cef"],
        ["bootstrap", "cef"],
        ["build", "cef"],
        ["test", "cef"],
        ["package", "linux-runtime"],
        ["check", "sanitizers"],
    ]
    for arguments in replacements {
        _ = try ColliderCommand.parseAsRoot(arguments)
    }
}

@Test
func inspectionCommandsDoNotCreateRunRecords() throws {
    for arguments in [
        ["status"],
        ["status", "swift-sdk"],
        ["runs", "list"],
        ["runs", "show"],
        ["logs", "list"],
        ["logs", "path"],
        ["logs", "tail"],
        ["tasks"],
        ["graph", "build", "all"],
    ] {
        let parsed = try ColliderCommand.parseAsRoot(arguments)
        let command = try #require(parsed as? any ColliderWorkspaceCommand)
        #expect(!command.recordsRun)
        #expect(!command.requiresExecutionAdmission)
    }
    let cacheStatus = try ColliderCommand.parseAsRoot(["cache", "status"])
    let cacheStatusCommand = try #require(cacheStatus as? any ColliderWorkspaceCommand)
    #expect(!cacheStatusCommand.recordsRun)
    #expect(!cacheStatusCommand.requiresExecutionAdmission)
    let measuredCacheStatus = try ColliderCommand.parseAsRoot(
        ["cache", "status", "--measure-allocations"])
    let measuredCacheStatusCommand = try #require(
        measuredCacheStatus as? any ColliderWorkspaceCommand)
    #expect(measuredCacheStatusCommand.recordsRun)
    #expect(measuredCacheStatusCommand.requiresBuilderIdentity)
    let build = try ColliderCommand.parseAsRoot(["build", "core"])
    let buildCommand = try #require(build as? any ColliderWorkspaceCommand)
    #expect(buildCommand.recordsRun)
    #expect(buildCommand.requiresExecutionAdmission)
    let package = try ColliderCommand.parseAsRoot(["package", "linux-runtime"])
    let packageCommand = try #require(package as? any ColliderWorkspaceCommand)
    #expect(packageCommand.recordsRun)
    #expect(packageCommand.requiresExecutionAdmission)
}

@Test
func dryRunsDoNotAcquireAdmissionOrWriteRunHistory() throws {
    for arguments in [
        ["build", "core", "--dry-run"],
        ["clean", "core", "--dry-run"],
        ["cache", "prune", "--dry-run"],
        ["doctor", "all"],
        ["doctor", "all", "--dry-run"],
    ] {
        let parsed = try ColliderCommand.parseAsRoot(arguments)
        let command = try #require(parsed as? any ColliderWorkspaceCommand)
        #expect(!command.requiresExecutionAdmission)
        #expect(!command.recordsRun)
    }
}

@Test
func planningAVerificationTakesNoVerificationLock() throws {
    // The lock is builder-owned and exclusive. A dry plan that took it would
    // not merely over-serialize: it stays in the invoking account, which
    // cannot lock that file at all, so planning would fail on permissions
    // where it is supposed to answer a question.
    for arguments in [
        ["verify", "all"],
        ["test", "runtime"],
        ["check", "sanitizers"],
        ["benchmark"],
    ] {
        let executing = try ColliderCommand.parseAsRoot(arguments)
        let executingCommand = try #require(
            executing as? any ColliderWorkspaceCommand)
        #expect(executingCommand.requiresExclusiveVerification)

        let planning = try ColliderCommand.parseAsRoot(arguments + ["--dry-run"])
        let planningCommand = try #require(
            planning as? any ColliderWorkspaceCommand)
        #expect(!planningCommand.requiresExclusiveVerification)
        #expect(!planningCommand.requiresExecutionAdmission)
    }
}

@Test
func onlyVerificationsSerializeAgainstEachOther() throws {
    // Building and packaging take host execution admission, which is what
    // keeps one thing running at a time. Serializing them against
    // verifications as well would say two different things about the same
    // exclusion.
    for arguments in [
        ["build", "core"],
        ["package", "linux-runtime"],
        ["clean", "core"],
        ["cache", "prune"],
    ] {
        let parsed = try ColliderCommand.parseAsRoot(arguments)
        let command = try #require(parsed as? any ColliderWorkspaceCommand)
        #expect(!command.requiresExclusiveVerification)
        #expect(command.requiresExecutionAdmission)
    }
}

@Test
func plannedIdentityCanBeReadAsTheBuilderWithoutExecuting() throws {
    let parsed = try ColliderCommand.parseAsRoot([
        "build", "all", "--dry-run", "--as-builder",
        "--explain-identity", "core.native-sdk.linux-arm64",
    ])
    let command = try #require(parsed as? any ColliderWorkspaceCommand)

    // Crossing for the answer alone: the builder computes the plan, nothing
    // executes, no admission is taken, and no run history is written.
    #expect(command.requiresBuilderIdentity)
    #expect(!command.requiresExecutionAdmission)
    #expect(!command.recordsRun)

    let ordinary = try ColliderCommand.parseAsRoot(["build", "all", "--dry-run"])
    let ordinaryCommand = try #require(ordinary as? any ColliderWorkspaceCommand)
    #expect(!ordinaryCommand.requiresBuilderIdentity)
}

@Test
func readingAPlanAsTheBuilderRequiresADryRun() {
    #expect(throws: (any Error).self) {
        try ColliderCommand.parseAsRoot(["build", "all", "--as-builder"])
    }
}

@Test
func mutatingCommandsAcquireHostExecutionAdmission() throws {
    for arguments in [
        ["build", "core"],
        ["clean", "core"],
        ["cache", "prune"],
    ] {
        let parsed = try ColliderCommand.parseAsRoot(arguments)
        let command = try #require(parsed as? any ColliderWorkspaceCommand)
        #expect(command.requiresExecutionAdmission)
    }
}

@Test
func hostExecutionAdmissionLivesOutsideTheCheckout() {
    let hostBuildRoot = FilePath("/host/build")
    #expect(
        hostExecutionAdmissionLockPath(
            hostBuildRoot: hostBuildRoot,
            provisionedMachineLease: nil)
            == FilePath("/host/build/state/locks/host-execution.lock"))
    #expect(
        hostExecutionAdmissionLockPath(
            hostBuildRoot: hostBuildRoot,
            provisionedMachineLease: FilePath("/absent/host-execution.lock"))
            == FilePath("/host/build/state/locks/host-execution.lock"))
}

/// A provisioned host serializes every account against one inode, so the
/// installed lease supersedes the per-user lock whenever it is present.
@Test
func provisionedMachineLeaseSupersedesPerUserAdmission() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-machine-lease-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let lease = FilePath(directory.appendingPathComponent("host-execution.lock").path)
    try Data().write(to: URL(fileURLWithPath: lease.string))

    #expect(
        hostExecutionAdmissionLockPath(
            hostBuildRoot: FilePath("/host/build"),
            provisionedMachineLease: lease) == lease)
}
