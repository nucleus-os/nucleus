import Foundation
import Synchronization
import SystemPackage
import Testing

@testable import ColliderCore

@Test func aSandboxReachesOnlyWhatItsActionDeclares() async throws {
    let reached = Mutex<[FilePath]>([])
    let declared = ActionRequirements(
        effects: [
            ActionEffect(.read, scope: .input(FilePath("/inputs/image-id"))),
            ActionEffect(.read, scope: .checkout(FilePath("/checkout/core"))),
        ],
        lane: .sandbox,
        executionPlatform: .linuxX86_64Native,
        artifactTarget: .linuxX86_64)
    let sandbox = ActionSandboxExecutor(
        run: { execution in
            reached.withLock { $0 += execution.mounts.map(\.source) }
            return CommandResult(status: 0)
        }
    ).scoped(to: declared)

    // A tree the action declared is a tree it may mount.
    try await sandbox.run(
        fixtureExecution(mounting: [FilePath("/checkout/core/swift-core")]))
    #expect(reached.withLock { $0 } == [FilePath("/checkout/core/swift-core")])

    // A tree it did not declare is not, and the container never starts.
    await #expect(throws: ActionSandboxScopeFailure.self) {
        try await sandbox.run(
            fixtureExecution(mounting: [FilePath("/checkout/react-native")]))
    }
    #expect(reached.withLock { $0 } == [FilePath("/checkout/core/swift-core")])

    // Reading a tree is not writing it.
    await #expect(throws: ActionSandboxScopeFailure.self) {
        try await sandbox.run(
            fixtureExecution(
                exporting: [FilePath("/checkout/core/swift-core/generated")]))
    }
}

@Test func aPipelineActionDeclaresWhatItMounts() async throws {
    let execution = fixtureExecution(mounting: [FilePath("/checkout/core")])
    let pipeline = try SandboxExecutionPipeline([execution])
    let ran = Mutex(false)
    let sandbox = ActionSandboxExecutor(
        run: { _ in
            ran.withLock { $0 = true }
            return CommandResult(status: 0)
        }
    ).scoped(to: pipeline.requirements)

    // An action that is its pipeline derives its declaration from the same
    // executions, so the boundary holds without the action restating it.
    try await sandbox.run(execution)
    #expect(ran.withLock { $0 })
}

@Test func aWorkspaceDeclarationBoundsHowMuchOfItIsMounted() async throws {
    let workspace = fixtureWorkspace()
    let declared = ActionRequirements(
        effects: [ActionEffect(.read, scope: .input(FilePath("/inputs/image-id")))],
        persistentWorkspaceEffects: [
            ActionPersistentWorkspaceEffect(
                workspace: workspace,
                target: "/src",
                access: .readWrite)
        ],
        lane: .sandbox,
        executionPlatform: .linuxX86_64Native,
        artifactTarget: .linuxX86_64)
    let sandbox = ActionSandboxExecutor(
        run: { _ in CommandResult(status: 0) }
    ).scoped(to: declared)

    // Mounting less of a workspace than was declared stays within the
    // declaration. Mounting it somewhere else does not.
    try await sandbox.run(
        fixtureExecution(
            attaching: [
                SandboxPersistentWorkspaceMount(
                    workspace: workspace,
                    target: "/src",
                    access: .readOnly)
            ]))
    await #expect(throws: ActionSandboxScopeFailure.self) {
        try await sandbox.run(
            fixtureExecution(
                attaching: [
                    SandboxPersistentWorkspaceMount(
                        workspace: workspace,
                        target: "/elsewhere",
                        access: .readOnly)
                ]))
    }
}

private func fixtureWorkspace() -> PersistentWorkspaceDeclaration {
    PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: "container-scope-fixture",
            artifactTarget: .linuxX86_64,
            role: "source"),
        capacityBytes: 64 * 1_024 * 1_024 * 1_024)
}

private func fixtureExecution(
    mounting readOnly: [FilePath] = [],
    exporting boundedExports: [FilePath] = [],
    attaching workspaces: [SandboxPersistentWorkspaceMount] = []
) -> SandboxExecution {
    SandboxExecution(
        executionPlatform: .linuxX86_64Native,
        artifactTarget: .linuxX86_64,
        environmentRecord: FilePath("/inputs/image-id"),
        hostname: "fixture",
        workingDirectory: "/workspace",
        hostWorkingDirectory: FilePath("/checkout"),
        mounts: readOnly.map {
            SandboxMount(source: $0, target: "/workspace", access: .readOnly)
        }
            + boundedExports.map {
                SandboxMount(boundedExport: $0, target: "/exports")
            },
        persistentWorkspaceMounts: workspaces,
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        resourceLimits: .build,
        sandboxEnvironment: [:],
        command: ["true"],
        environment: [:],
        output: .logged)
}
