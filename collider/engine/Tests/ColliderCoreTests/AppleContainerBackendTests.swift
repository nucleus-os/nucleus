#if os(macOS)
import ColliderCore
import Foundation
import Synchronization
import SystemPackage
import Testing

@testable import ColliderAppleContainer
@testable import ColliderRuntime

@Test func nativeAppleContainerFlagsEnforceTheHermeticBoundary() throws {
    let execution = OCIExecution(
        executionPlatform: .linuxARM64OCI,
        artifactTarget: .linuxX86_64,
        imageID: FilePath("/var/nucleus/image-id"),
        hostname: "fixture-builder",
        workingDirectory: "/src",
        hostWorkingDirectory: FilePath("/var/nucleus"),
        mounts: [
            OCIMount(
                source: FilePath("/var/nucleus/source"),
                target: "/src",
                access: .readOnly),
            OCIMount(
                boundedExport: FilePath("/var/nucleus/output"),
                target: "/build"),
        ],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        executableRequirements: [
            OCIExecutableRequirement(
                architecture: .x86_64,
                executable: "/fixture/x86-tool")
        ],
        resourceLimits: .build,
        containerEnvironment: ["BUILD_MODE": "fixture"],
        command: ["fixture", "compile"],
        environment: [:],
        output: .logged)

    let flags = try appleContainerFlags(
        execution,
        name: "fixture-builder-id")
    try flags.management.validate()

    #expect(flags.management.networks == ["collider-internal"])
    #expect(flags.management.platform == "linux/arm64")
    #expect(flags.management.dnsDisabled)
    #expect(flags.management.capDrop == ["ALL"])
    #expect(flags.management.readOnly)
    #expect(flags.management.rosetta)
    #expect(flags.management.name == "fixture-builder-id")
    #expect(flags.management.tmpFs == ["/home/collider", "/tmp"])
    #expect(flags.process.uid == 1000)
    #expect(flags.process.gid == 1000)
    #expect(flags.process.env == ["BUILD_MODE=fixture"])
    #expect(flags.process.cwd == "/src")
    #expect(
        flags.process.ulimits == [
            "nproc=32768:32768",
            "nofile=131072:131072",
        ])
    #expect(flags.resource.cpus == 24)
    #expect(flags.resource.memory == String(128 * 1_024 * 1_024 * 1_024))
    #expect(
        flags.management.mounts.contains(
            "type=bind,source=/var/nucleus/source,target=/src,readonly"))
    #expect(
        flags.management.mounts.contains(
            "type=bind,source=/var/nucleus/output,target=/build"))
    #expect(!flags.management.mounts.contains { $0.contains("target=/tmp") })

    let writableRootExecution = OCIExecution(
        executionPlatform: .linuxARM64OCI,
        artifactTarget: .linuxARM64,
        imageID: FilePath("/var/nucleus/image-id"),
        hostname: "fixture-package-manager",
        workingDirectory: "/",
        hostWorkingDirectory: FilePath("/var/nucleus"),
        mounts: [],
        userPolicy: OCIUserPolicy(userID: 0, groupID: 0),
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .writableRoot,
        resourceLimits: .build,
        containerEnvironment: [:],
        command: ["dpkg", "--version"],
        environment: [:],
        output: .logged)
    let writableRootFlags = try appleContainerFlags(
        writableRootExecution,
        name: "fixture-package-manager")
    #expect(!writableRootFlags.management.readOnly)
    #expect(writableRootFlags.management.capDrop == ["ALL"])
    #expect(writableRootFlags.management.networks == ["collider-internal"])

    let alternateConfiguration = OCIRuntimeConfiguration(
        isolatedNetwork: "alternate-isolated",
        guestHome: "/home/alternate",
        managedLabels: ["example.alternate.managed=true"],
        managedLabelNamespace: "example.alternate",
        persistentWorkspaceOwner: "fixture-owner",
        loggerLabel: "example.alternate.container")
    let alternateFlags = try appleContainerFlags(
        execution,
        name: "alternate-builder-id",
        configuration: alternateConfiguration)
    #expect(alternateFlags.management.networks == ["alternate-isolated"])
    #expect(alternateFlags.management.labels == ["example.alternate.managed=true"])
    #expect(alternateFlags.management.tmpFs.contains("/home/alternate"))
    #expect(alternateFlags.management.networks != flags.management.networks)

}

@Test func appleContainerCleanupDeletesAndVerifiesTheExactName() async throws {
    let fixture = AppleContainerCleanupFixture(remainingChecks: 0)
    let name = "fixture-cleanup-exact"
    let cleanup = AppleContainerCleanup(
        name: name,
        delete: { await fixture.recordDelete(name) },
        exists: { await fixture.exists() })

    async let first: Void = cleanup.deleteAndVerify()
    async let second: Void = cleanup.deleteAndVerify()
    _ = try await (first, second)

    let deletedNames = await fixture.deletedNames
    #expect(deletedNames == [name])
}

@Test func appleContainerCleanupRetriesUntilTheNameDisappears() async throws {
    let fixture = AppleContainerCleanupFixture(remainingChecks: 1)
    let name = "fixture-cleanup-retry"
    let cleanup = AppleContainerCleanup(
        name: name,
        delete: { await fixture.recordDelete(name) },
        exists: { await fixture.exists() })

    try await cleanup.deleteAndVerify()

    let deletedNames = await fixture.deletedNames
    #expect(deletedNames == [name, name])
}

@Test func appleContainerCleanupFinishesAfterCallerCancellation() async throws {
    let fixture = AppleContainerCleanupFixture(remainingChecks: 1)
    let name = "fixture-cleanup-cancellation"
    let cleanup = AppleContainerCleanup(
        name: name,
        delete: { await fixture.recordDelete(name) },
        exists: { await fixture.exists() })
    let operation = Task {
        try await cleanup.deleteAndVerify()
    }

    try await ContinuousClock().sleep(for: .milliseconds(20))
    operation.cancel()
    try await operation.value

    #expect(await fixture.deletedNames == [name, name])
}

@Test func appleContainerBuilderSessionDeletesBuilderAfterSuccess() async throws {
    let fixture = AppleContainerCleanupFixture(remainingChecks: 0)
    let name = "fixture-builder"
    let session = AppleContainerBuilderSession(
        cleanup: AppleContainerCleanup(
            name: name,
            delete: { await fixture.recordDelete(name) },
            exists: { await fixture.exists() }))

    let imageID = try await session.run { "fixture-image" }

    #expect(imageID == "fixture-image")
    #expect(await fixture.deletedNames == [name])
    #expect(await !fixture.exists())
}

@Test func appleContainerBuilderSessionDeletesBuilderAfterFailure() async {
    let fixture = AppleContainerCleanupFixture(remainingChecks: 0)
    let name = "fixture-builder-failure"
    let session = AppleContainerBuilderSession(
        cleanup: AppleContainerCleanup(
            name: name,
            delete: { await fixture.recordDelete(name) },
            exists: { await fixture.exists() }))

    await #expect(throws: BuilderOperationFailure.self) {
        try await session.run {
            throw BuilderOperationFailure()
        }
    }

    #expect(await fixture.deletedNames == [name])
    #expect(await !fixture.exists())
}

@Test func appleContainerBuilderSessionDeletesBuilderAfterCancellation() async {
    let fixture = AppleContainerCleanupFixture(remainingChecks: 0)
    let name = "fixture-builder-cancellation"
    let session = AppleContainerBuilderSession(
        cleanup: AppleContainerCleanup(
            name: name,
            delete: { await fixture.recordDelete(name) },
            exists: { await fixture.exists() }))

    await #expect(throws: CancellationError.self) {
        try await session.run {
            throw CancellationError()
        }
    }

    #expect(await fixture.deletedNames == [name])
    #expect(await !fixture.exists())
}

@Test func appleExecutorTranslatesTheHermeticOCIContract() throws {
    let root = FilePath("/var/nucleus")
    let preparation = OCIImagePreparation(
        executionPlatform: .linuxARM64OCI,
        context: root.appending("context"),
        containerFile: root.appending("context/Containerfile"),
        imageID: root.appending("image-id"),
        imageName: "localhost/nucleus-build",
        environment: ["PATH": "/usr/bin"])
    let buildArguments = appleContainerBuildArguments(preparation)
    #expect(buildArguments.contains("linux/arm64"))
    let networkIndex = try #require(buildArguments.firstIndex(of: "--network"))
    #expect(buildArguments[networkIndex + 1] == "none")
    #expect(buildArguments.contains("--pull"))
    #expect(buildArguments.contains("plain"))
    #expect(buildArguments.contains(preparation.imageName))
    #expect(buildArguments.contains(preparation.containerFile.string))
    #expect(buildArguments.last == preparation.context.string)

    let localPreparation = OCIImagePreparation(
        executionPlatform: .linuxARM64OCI,
        context: root.appending("entrypoint-context"),
        containerFile: root.appending("entrypoint-context/Containerfile"),
        imageID: root.appending("entrypoint-image-id"),
        imageName: "localhost/nucleus-build",
        baseImageSource: .local,
        localBaseImageID: root.appending("dependency-image-id"),
        environment: [:])
    #expect(!appleContainerBuildArguments(localPreparation).contains("--pull"))

    let digest = "sha256:" + String(repeating: "d", count: 64)
    let name = "localhost/nucleus-build:latest"

    let execution = OCIExecution(
        executionPlatform: .linuxARM64OCI,
        artifactTarget: .linuxX86_64,
        imageID: root.appending("image-id"),
        hostname: "fixture-build",
        workingDirectory: "/source",
        hostWorkingDirectory: root,
        mounts: [
            OCIMount(
                source: root.appending("source"),
                target: "/source",
                access: .readOnly),
            OCIMount(
                boundedExport: root.appending("output"),
                target: "/output"),
        ],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        executableRequirements: [
            OCIExecutableRequirement(
                architecture: .x86_64,
                executable: "/fixture/x86-tool")
        ],
        resourceLimits: OCIResourceLimits(
            cpuCount: 16,
            memoryBytes: 88 * 1_024 * 1_024 * 1_024,
            processCount: 32_768),
        containerEnvironment: ["LANG": "C.UTF-8"],
        command: ["ninja", "all"],
        environment: ["PATH": "/usr/bin"],
        output: .logged)
    let executionName = appleContainerName(for: execution)
    #expect(
        executionName.hasPrefix("fixture-build-")
            && executionName != "fixture-build")
    let secondExecutionName = appleContainerName(for: execution)
    #expect(secondExecutionName != executionName)
    #expect(ociImageReference("\(name)\n\(digest)") == name)

    let flags = try appleContainerFlags(
        execution,
        name: executionName)
    #expect(flags.management.rosetta)
    #expect(flags.management.networks == ["collider-internal"])
    #expect(flags.management.dnsDisabled)
    #expect(flags.management.capDrop == ["ALL"])
    #expect(flags.management.readOnly)
    #expect(flags.management.tmpFs.contains("/tmp"))
    #expect(flags.management.tmpFs.contains("/home/collider"))
    #expect(flags.resource.cpus == 16)
    #expect(flags.resource.memory == String(88 * 1_024 * 1_024 * 1_024))
    #expect(
        flags.management.mounts.contains(
            "type=bind,source=/var/nucleus/source,target=/source,readonly"))
    #expect(
        flags.management.mounts.contains(
            "type=bind,source=/var/nucleus/output,target=/output"))

    let armExecution = OCIExecution(
        executionPlatform: .linuxARM64OCI,
        artifactTarget: .linuxARM64,
        imageID: root.appending("arm-image-id"),
        hostname: "fixture-arm-build",
        workingDirectory: "/source",
        hostWorkingDirectory: root,
        mounts: [],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        resourceLimits: .build,
        containerEnvironment: [:],
        command: ["uname", "-m"],
        environment: ["PATH": "/usr/bin"],
        output: .logged)
    let armFlags = try appleContainerFlags(
        armExecution,
        name: appleContainerName(for: armExecution))
    #expect(armFlags.management.platform == "linux/arm64")
    #expect(!armFlags.management.rosetta)

    let untranslatedIntelArtifact = OCIExecution(
        executionPlatform: .linuxARM64OCI,
        artifactTarget: .linuxX86_64,
        imageID: root.appending("arm-image-id"),
        hostname: "fixture-intel-build",
        workingDirectory: "/source",
        hostWorkingDirectory: root,
        mounts: [],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        resourceLimits: .build,
        containerEnvironment: [:],
        command: ["true"],
        environment: ["PATH": "/usr/bin"],
        output: .logged)
    let untranslatedFlags = try appleContainerFlags(
        untranslatedIntelArtifact,
        name: appleContainerName(for: untranslatedIntelArtifact))
    #expect(!untranslatedFlags.management.rosetta)
}

private actor AppleContainerCleanupFixture {
    private var remainingChecks: Int
    private(set) var deletedNames: [String] = []

    init(remainingChecks: Int) {
        self.remainingChecks = remainingChecks
    }

    func recordDelete(_ name: String) {
        deletedNames.append(name)
    }

    func exists() -> Bool {
        guard remainingChecks > 0 else { return false }
        remainingChecks -= 1
        return true
    }
}

private struct BuilderOperationFailure: Error {}
#endif
