import ColliderCore
import ColliderEngine
import ColliderPersistence
import Foundation
import Synchronization
import SystemPackage
import Testing

@testable import ColliderRuntime

@Test func sandboxExecutionRejectsDuplicateMountTargets() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-build-container-invalid-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true)
    let environmentRecord = root.appendingPathComponent("image-id")
    try Data(("sha256:" + String(repeating: "b", count: 64) + "\n").utf8)
        .write(to: environmentRecord)

    await #expect(throws: RuntimeFailure.self) {
        try await ColliderRuntime().runSandbox(
            SandboxExecution(
                executionPlatform: .linuxX86_64Native,
                artifactTarget: .linuxX86_64,
                environmentRecord: FilePath(environmentRecord.path),
                hostname: "fixture-builder",
                workingDirectory: "/src",
                hostWorkingDirectory: FilePath(root.path),
                mounts: [
                    SandboxMount(
                        source: FilePath(root.path),
                        target: "/src",
                        access: .readOnly),
                    SandboxMount(
                        source: FilePath(root.path),
                        target: "/src",
                        access: .readOnly),
                ],
                userPolicy: .builder,
                capabilityPolicy: .dropAll,
                privilegePolicy: .prohibitAcquisition,
                processFilesystemPolicy: .standard,
                resourceLimits: .build,
                sandboxEnvironment: [:],
                command: ["fixture"],
                environment: [:],
                output: .logged),
            stage: TaskID(rawValue: "fixture.invalid-build-container"))
    }
}

/// A read-only tree laid inside a read-only workspace is safe: nothing writes
/// the workspace through the region the tree hides.
@Test func sandboxExecutionAcceptsAReadOnlyMountInsideAReadOnlyWorkspace() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-readonly-workspace-overlay-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let environmentRecord = root.appendingPathComponent("image-id")
    try Data(("sha256:" + String(repeating: "b", count: 64) + "\n").utf8)
        .write(to: environmentRecord)
    let workspace = PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: "fixture-source",
            artifactTarget: .linuxX86_64,
            role: "source"),
        capacityBytes: 1_024 * 1_024)

    var reported: String?
    do {
        try await ColliderRuntime().runSandbox(
            SandboxExecution(
                executionPlatform: .linuxX86_64Native,
                artifactTarget: .linuxX86_64,
                environmentRecord: FilePath(environmentRecord.path),
                hostname: "fixture-builder",
                workingDirectory: "/src",
                hostWorkingDirectory: FilePath(root.path),
                mounts: [
                    SandboxMount(
                        source: FilePath(root.path),
                        target: "/src/device/nucleus",
                        access: .readOnly)
                ],
                persistentWorkspaceMounts: [
                    SandboxPersistentWorkspaceMount(
                        workspace: workspace,
                        target: "/src",
                        access: .readOnly)
                ],
                userPolicy: .builder,
                capabilityPolicy: .dropAll,
                privilegePolicy: .prohibitAcquisition,
                processFilesystemPolicy: .standard,
                resourceLimits: .build,
                sandboxEnvironment: [:],
                command: ["fixture"],
                environment: [:],
                output: .logged),
            stage: TaskID(rawValue: "fixture.readonly-overlay"))
    } catch {
        reported = "\(error)"
    }
    // No sandbox is configured here, so the execution cannot complete. What
    // must not happen is rejection before it is ever attempted.
    #expect(reported?.contains("overlapping Sandbox mount") != true)
}

@Test func sandboxExecutionRejectsHostAndPersistentWorkspaceMountOverlap() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-persistent-workspace-overlap-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let environmentRecord = root.appendingPathComponent("image-id")
    try Data(("sha256:" + String(repeating: "b", count: 64) + "\n").utf8)
        .write(to: environmentRecord)
    let workspace = PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: "fixture-build",
            artifactTarget: .linuxX86_64,
            role: "build"),
        capacityBytes: 1_024 * 1_024)

    await #expect(throws: RuntimeFailure.self) {
        try await ColliderRuntime().runSandbox(
            SandboxExecution(
                executionPlatform: .linuxX86_64Native,
                artifactTarget: .linuxX86_64,
                environmentRecord: FilePath(environmentRecord.path),
                hostname: "fixture-builder",
                workingDirectory: "/src",
                hostWorkingDirectory: FilePath(root.path),
                mounts: [
                    SandboxMount(
                        source: FilePath(root.path),
                        target: "/build/source",
                        access: .readOnly)
                ],
                persistentWorkspaceMounts: [
                    SandboxPersistentWorkspaceMount(
                        workspace: workspace,
                        target: "/build",
                        access: .readWrite)
                ],
                userPolicy: .builder,
                capabilityPolicy: .dropAll,
                privilegePolicy: .prohibitAcquisition,
                processFilesystemPolicy: .standard,
                resourceLimits: .build,
                sandboxEnvironment: [:],
                command: ["fixture"],
                environment: [:],
                output: .logged),
            stage: TaskID(rawValue: "fixture.persistent-workspace-overlap"))
    }
}

@Test func runtimeInterruptionImmediatelyInvokesLateCleanupRegistration() async {
    let cancellation = RuntimeCancellation()
    let invocationCount = Mutex(0)
    await cancellation.interruptAll()

    let registration = await cancellation.register {
        invocationCount.withLock { $0 += 1 }
    }
    await cancellation.cancelAll()
    await cancellation.unregister(registration)

    #expect(invocationCount.withLock { $0 } == 1)
}

@Test func sandboxPolicyValidationIsBackendIndependent() throws {
    try validateSandboxPlatform(.linuxX86_64Native)
    #expect(throws: SandboxExecutorFailure.self) {
        try validateSandboxPlatform(
            ExecutionPlatform(
                environment: .native,
                operatingSystem: .linux,
                architecture: .arm64))
    }
}
