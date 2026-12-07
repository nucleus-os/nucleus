import ColliderCore
import ColliderEngine
import ColliderPersistence
import Foundation
import Synchronization
import SystemPackage
import Testing

@testable import ColliderRuntime

@Test func ociExecutionRejectsDuplicateMountTargets() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-build-container-invalid-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true)
    let imageID = root.appendingPathComponent("image-id")
    try Data(("sha256:" + String(repeating: "b", count: 64) + "\n").utf8)
        .write(to: imageID)

    await #expect(throws: RuntimeFailure.self) {
        try await ColliderRuntime().runOCI(
            OCIExecution(
                executionPlatform: .linuxAMD64OCI,
                artifactTarget: .linuxX86_64,
                imageID: FilePath(imageID.path),
                hostname: "fixture-builder",
                workingDirectory: "/src",
                hostWorkingDirectory: FilePath(root.path),
                mounts: [
                    OCIMount(
                        source: FilePath(root.path),
                        target: "/src",
                        access: .readOnly),
                    OCIMount(
                        source: FilePath(root.path),
                        target: "/src",
                        access: .readOnly),
                ],
                userPolicy: .builder,
                capabilityPolicy: .dropAll,
                privilegePolicy: .prohibitAcquisition,
                processFilesystemPolicy: .standard,
                resourceLimits: .build,
                containerEnvironment: [:],
                command: ["fixture"],
                environment: [:],
                output: .logged),
            stage: TaskID(rawValue: "fixture.invalid-build-container"))
    }
}

/// A read-only tree laid inside a read-only workspace is safe: nothing writes
/// the workspace through the region the tree hides.
@Test func ociExecutionAcceptsAReadOnlyMountInsideAReadOnlyWorkspace() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-readonly-workspace-overlay-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let imageID = root.appendingPathComponent("image-id")
    try Data(("sha256:" + String(repeating: "b", count: 64) + "\n").utf8)
        .write(to: imageID)
    let workspace = PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: "fixture-source",
            artifactTarget: .linuxARM64,
            role: "source"),
        capacityBytes: 1_024 * 1_024)

    var reported: String?
    do {
        try await ColliderRuntime().runOCI(
            OCIExecution(
                executionPlatform: .linuxARM64OCI,
                artifactTarget: .linuxARM64,
                imageID: FilePath(imageID.path),
                hostname: "fixture-builder",
                workingDirectory: "/src",
                hostWorkingDirectory: FilePath(root.path),
                mounts: [
                    OCIMount(
                        source: FilePath(root.path),
                        target: "/src/device/nucleus",
                        access: .readOnly)
                ],
                persistentWorkspaceMounts: [
                    OCIPersistentWorkspaceMount(
                        workspace: workspace,
                        target: "/src",
                        access: .readOnly)
                ],
                userPolicy: .builder,
                capabilityPolicy: .dropAll,
                privilegePolicy: .prohibitAcquisition,
                processFilesystemPolicy: .standard,
                resourceLimits: .build,
                containerEnvironment: [:],
                command: ["fixture"],
                environment: [:],
                output: .logged),
            stage: TaskID(rawValue: "fixture.readonly-overlay"))
    } catch {
        reported = "\(error)"
    }
    // No container backend is injected here, so the execution cannot complete.
    // What must not happen is rejection before it is ever attempted.
    #expect(reported?.contains("overlapping OCI mount") != true)
}

@Test func ociExecutionRejectsHostAndPersistentWorkspaceMountOverlap() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-persistent-workspace-overlap-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let imageID = root.appendingPathComponent("image-id")
    try Data(("sha256:" + String(repeating: "b", count: 64) + "\n").utf8)
        .write(to: imageID)
    let workspace = PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: "fixture-build",
            artifactTarget: .linuxARM64,
            role: "build"),
        capacityBytes: 1_024 * 1_024)

    await #expect(throws: RuntimeFailure.self) {
        try await ColliderRuntime().runOCI(
            OCIExecution(
                executionPlatform: .linuxARM64OCI,
                artifactTarget: .linuxARM64,
                imageID: FilePath(imageID.path),
                hostname: "fixture-builder",
                workingDirectory: "/src",
                hostWorkingDirectory: FilePath(root.path),
                mounts: [
                    OCIMount(
                        source: FilePath(root.path),
                        target: "/build/source",
                        access: .readOnly)
                ],
                persistentWorkspaceMounts: [
                    OCIPersistentWorkspaceMount(
                        workspace: workspace,
                        target: "/build",
                        access: .readWrite)
                ],
                userPolicy: .builder,
                capabilityPolicy: .dropAll,
                privilegePolicy: .prohibitAcquisition,
                processFilesystemPolicy: .standard,
                resourceLimits: .build,
                containerEnvironment: [:],
                command: ["fixture"],
                environment: [:],
                output: .logged),
            stage: TaskID(rawValue: "fixture.persistent-workspace-overlap"))
    }
}

@Test func runtimeExecutesOCIThroughTheInjectedBackend() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-oci-backend-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
        at: root,
        withIntermediateDirectories: true)
    let context = root.appendingPathComponent("context", isDirectory: true)
    let product = root.appendingPathComponent("product", isDirectory: true)
    let output = root.appendingPathComponent("output", isDirectory: true)
    try FileManager.default.createDirectory(
        at: context,
        withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: product,
        withIntermediateDirectories: true)
    let containerFile = context.appendingPathComponent("Containerfile")
    try Data(
        ("FROM debian@sha256:" + String(repeating: "a", count: 64) + "\n").utf8
    ).write(to: containerFile)

    let backend = RecordingOCIBackend()
    let configuration = OCIRuntimeConfiguration(
        isolatedNetwork: "fixture-isolated",
        guestHome: "/home/fixture",
        managedLabels: ["example.fixture.managed=true"],
        managedLabelNamespace: "example.fixture",
        persistentWorkspaceOwner: "fixture-owner",
        loggerLabel: "example.fixture")
    let runtime = ColliderRuntime(
        downloadCacheRoot: FilePath(root.appendingPathComponent("cache").path),
        ociConfiguration: configuration,
        ociBackend: backend)
    let imageID = root.appendingPathComponent("image-id")
    let preparation = OCIImagePreparation(
        executionPlatform: .linuxARM64OCI,
        context: FilePath(context.path),
        containerFile: FilePath(containerFile.path),
        imageID: FilePath(imageID.path),
        imageName: "localhost/fixture",
        environment: [:])
    try await runtime.prepareOCIImage(
        preparation,
        stage: TaskID(rawValue: "fixture.prepare"))

    let execution = OCIExecution(
        executionPlatform: .linuxARM64OCI,
        artifactTarget: .linuxARM64,
        imageID: FilePath(imageID.path),
        hostname: "fixture",
        workingDirectory: "/src",
        hostWorkingDirectory: FilePath(root.path),
        mounts: [
            OCIMount(
                source: FilePath(context.path),
                target: "/src",
                access: .readOnly),
            OCIMount(
                source: FilePath(product.path),
                target: "/src/device/nucleus/product",
                access: .readOnly),
            OCIMount(
                boundedExport: FilePath(output.path),
                target: "/output"),
        ],
        persistentWorkspaceMounts: [
            OCIPersistentWorkspaceMount(
                workspace: PersistentWorkspaceDeclaration(
                    identity: PersistentWorkspaceIdentity(
                        key: "fixture-output",
                        artifactTarget: .linuxARM64,
                        role: "build"),
                    capacityBytes: 1_024 * 1_024),
                target: "/src/out",
                access: .readWrite)
        ],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        resourceLimits: .build,
        containerEnvironment: [:],
        command: ["true"],
        environment: [:],
        output: .captured(limit: 128))
    let observations = try await runtime.execute(
        try fixtureOCIExecutionAction(execution),
        stage: TaskID(rawValue: "fixture.execute"))

    #expect(observations.containerExecutions.count == 1)
    #expect(observations.containerExecutions.first?.status == 0)
    #expect(observations.containerExecutions.first?.artifactTarget == .linuxARM64)
    #expect(observations.containerExecutions.first?.timings == .zero)
    #expect(await backend.preparation?.imageName == "localhost/fixture")
    let request = try #require(await backend.request)
    #expect(request.execution.command == ["true"])
    #expect(request.execution.persistentWorkspaceMounts.first?.target == "/src/out")
    #expect(request.configuration == configuration)
    #expect(request.stage == TaskID(rawValue: "fixture.execute"))
    await request.cancellation.interruptAll()
    #expect(await runtime.cancellation.wasInterrupted())

    #expect(try await runtime.ociRuntimeHealth().apiServerAppName == "fixture")
    #expect(
        try await runtime.ociRuntimeNetwork(named: "fixture-network").name
            == "fixture-network")
    #expect(try await runtime.ociRuntimeDiskUsage().reclaimableBytes == 6)
    #expect(try await runtime.ociImages().isEmpty)
    try await runtime.deleteOCIImages(references: ["fixture"])
    #expect(await backend.pruned)
    #expect(try await runtime.collectOrphanedOCIImageContent() == 8_192)
    #expect(await backend.collected)
}

@Test func externalCatalogPlansExecutesAndRecordsHostAndOCIWork() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-external-catalog-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = FilePath(directory.path)
    let imageID = root.appending("image-id")
    let hostTaskID = TaskID(rawValue: "external.prepare-image")
    let ociTaskID = TaskID(rawValue: "external.execute-container")
    let componentID = ComponentID(rawValue: "fixture")
    let imageDigest = "sha256:" + String(repeating: "c", count: 64)
    let execution = OCIExecution(
        executionPlatform: .linuxARM64OCI,
        artifactTarget: .linuxARM64,
        imageID: imageID,
        hostname: "external-catalog",
        workingDirectory: "/work",
        hostWorkingDirectory: root,
        mounts: [],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        resourceLimits: .build,
        containerEnvironment: [:],
        command: ["true"],
        environment: [:],
        output: .logged)
    let component = try ComponentDefinition(
        descriptor: ComponentDescriptor(
            id: componentID,
            canonicalName: "external",
            directoryName: "external"),
        tasks: [
            TaskDeclaration(
                id: hostTaskID,
                component: componentID,
                outputs: [OutputDeclaration(path: imageID, validation: .regularFile)],
                action: try fixtureWriteAction(imageID, bytes: Array(imageDigest.utf8))),
            TaskDeclaration(
                id: ociTaskID,
                component: componentID,
                dependencies: [hostTaskID],
                action: try fixtureOCIExecutionAction(execution)),
        ],
        entrypoints: [
            ComponentEntrypoint(id: .build, roots: [ociTaskID])
        ])
    let request = ComponentEntrypointRequest(spelling: "external", entrypoint: .build)
    let catalog = ComponentCatalog(
        components: [component],
        publicEntrypoints: [request])
    let registry = RunRegistry(root: root.appending("history"))
    let run = try await registry.begin(command: ["external-collider", "build"])
    let backend = RecordingOCIBackend()
    let runtime = ColliderRuntime(
        logging: CommandLogging(registry: registry, run: run),
        downloadCacheRoot: root.appending("downloads"),
        ociConfiguration: .engineDefault,
        ociBackend: backend)

    let report = try await ColliderEngine(runtime: runtime).execute(
        catalog: catalog,
        requests: [request],
        stateRoot: root.appending("state"),
        run: run,
        registry: registry)
    try await registry.finish(run, status: .succeeded)

    #expect(report.executed == [hostTaskID, ociTaskID])
    #expect(try String(contentsOfFile: imageID.string, encoding: .utf8) == imageDigest)
    #expect(await backend.request?.execution.command == ["true"])
    let manifest = try JSONDecoder().decode(
        RunManifest.self,
        from: Data(
            contentsOf: URL(fileURLWithPath: run.directory.appending("manifest.json").string)))
    #expect(manifest.status == .succeeded)
    #expect(manifest.tasks?[hostTaskID.rawValue]?.outcome == .executed)
    #expect(manifest.tasks?[ociTaskID.rawValue]?.outcome == .executed)
    #expect(
        manifest.tasks?[ociTaskID.rawValue]?.observations?.containerExecutions.count == 1)
}

@Test func missingCurrentOCIImageInvalidatesRecordedTaskOutput() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-missing-oci-image-\(UUID().uuidString)",
        isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = FilePath(directory.path)
    let context = root.appending("context")
    try FileManager.default.createDirectory(
        atPath: context.string,
        withIntermediateDirectories: true)
    let containerFile = context.appending("Containerfile")
    try Data(
        ("FROM ubuntu@sha256:" + String(repeating: "a", count: 64) + "\n").utf8
    ).write(to: URL(fileURLWithPath: containerFile.string))
    let imageID = root.appending("image-id")
    let preparation = OCIImagePreparation(
        executionPlatform: .linuxARM64OCI,
        context: context,
        containerFile: containerFile,
        imageID: imageID,
        imageName: "localhost/fixture-current-image",
        environment: [:])
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.prepare-current-image"),
        component: ComponentID(rawValue: "fixture"),
        inputs: [.file(containerFile)],
        outputs: [OutputDeclaration(path: imageID, validation: .regularFile)],
        action: try fixturePrepareOCIImageAction(preparation))
    let graph = try TaskGraph([task])
    let backend = MutableImageOCIBackend()
    let runtime = ColliderRuntime(
        downloadCacheRoot: root.appending("downloads"),
        ociConfiguration: .engineDefault,
        ociBackend: backend)
    let engine = ColliderEngine(runtime: runtime)
    let state = root.appending("state")

    let first = try await engine.execute(
        graph: graph,
        selected: [task.id],
        stateRoot: state)
    let clean = try await engine.execute(
        graph: graph,
        selected: [task.id],
        stateRoot: state)
    await backend.removeImages()
    let missing = try await engine.execute(
        graph: graph,
        selected: [task.id],
        stateRoot: state)

    #expect(first.executed == [task.id])
    #expect(clean.executed.isEmpty)
    #expect(missing.executed == [task.id])
    #expect(await backend.preparationCount == 2)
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

@Test func ociPolicyValidationIsBackendIndependent() throws {
    try validateOCIPlatform(.linuxAMD64OCI)
    try validateOCIPlatform(.linuxARM64OCI)
    #expect(throws: OCIExecutorFailure.self) {
        try validateOCIPlatform(
            ExecutionPlatform(
                environment: .native,
                operatingSystem: .linux,
                architecture: .arm64))
    }
}

@Test func taskPlanningReportsIndependentPlatformCoordinates() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-oci-plan-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(
        at: bin, withIntermediateDirectories: true)
    let container = bin.appendingPathComponent("container")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: container)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: container.path)

    let taskID = TaskID(rawValue: "fixture.oci-plan")
    let execution = OCIExecution(
        executionPlatform: .linuxARM64OCI,
        artifactTarget: .androidX86_64(apiLevel: 37),
        imageID: FilePath(root.appendingPathComponent("image-id").path),
        hostname: "fixture-builder",
        workingDirectory: "/source",
        hostWorkingDirectory: FilePath(root.path),
        mounts: [],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        resourceLimits: .build,
        containerEnvironment: [:],
        command: ["true"],
        environment: ["PATH": bin.path],
        output: .logged)
    let graph = try TaskGraph([
        TaskDeclaration(
            id: taskID,
            component: ComponentID(rawValue: "fixture"),
            action: try fixtureOCIExecutionAction(execution))
    ])

    let report = try await ColliderEngine(runtime: ColliderRuntime()).execute(
        graph: graph,
        selected: [taskID],
        stateRoot: FilePath(root.appendingPathComponent("state").path),
        options: TaskExecutionOptions(dryRun: true))
    let coordinates = try #require(report.plan.first?.coordinates)

    #expect(coordinates.runner == .current)
    #expect(coordinates.execution == .linuxARM64OCI)
    #expect(coordinates.backend == .appleContainer)
    #expect(coordinates.artifact == .androidX86_64(apiLevel: 37))
    #expect(report.executed.isEmpty)
}

private actor MutableImageOCIBackend: OCIRuntimeBackend {
    private let digest = "sha256:" + String(repeating: "b", count: 64)
    private var imageStates: [OCIImageState] = []
    private(set) var preparationCount = 0

    func prepareImage(_ preparation: OCIImagePreparation) async throws -> String {
        preparationCount += 1
        imageStates = [
            OCIImageState(
                reference: preparation.imageName + ":latest",
                repository: preparation.imageName,
                tag: "latest",
                digest: digest,
                creationDate: nil,
                active: false)
        ]
        return preparation.imageName + "\n" + digest
    }

    func execute(
        _: OCIRuntimeExecutionRequest
    ) async throws -> OCIRuntimeExecutionOutcome {
        OCIRuntimeExecutionOutcome(
            result: CommandResult(status: 0, standardOutput: ""),
            timings: .zero)
    }

    func images() async throws -> [OCIImageState] {
        imageStates
    }

    func removeImages() {
        imageStates = []
    }
}

private actor RecordingOCIBackend: OCIRuntimeBackend {
    private(set) var preparation: OCIImagePreparation?
    private(set) var request: OCIRuntimeExecutionRequest?
    private(set) var pruned = false
    private(set) var collected = false

    func prepareImage(_ preparation: OCIImagePreparation) async throws -> String {
        self.preparation = preparation
        return
            preparation.imageName + "\nsha256:"
            + String(repeating: "b", count: 64)
    }

    func execute(
        _ request: OCIRuntimeExecutionRequest
    ) async throws -> OCIRuntimeExecutionOutcome {
        self.request = request
        return OCIRuntimeExecutionOutcome(
            result: CommandResult(status: 0, standardOutput: "fixture-output"),
            timings: .zero)
    }

    func health() async throws -> OCIRuntimeHealth {
        OCIRuntimeHealth(
            appRoot: URL(fileURLWithPath: "/fixture/app"),
            installRoot: URL(fileURLWithPath: "/fixture/install"),
            apiServerVersion: "fixture",
            apiServerCommit: "fixture",
            apiServerBuild: "fixture",
            apiServerAppName: "fixture")
    }

    func network(named name: String) async throws -> OCIRuntimeNetworkState {
        OCIRuntimeNetworkState(name: name, mode: "fixture")
    }

    func diskUsage(
        configuration _: OCIRuntimeConfiguration
    ) async throws -> OCIRuntimeDiskUsage {
        let usage = { (bytes: UInt64) in
            OCIRuntimeResourceUsage(
                active: 0,
                reclaimable: bytes,
                sizeInBytes: bytes,
                total: 1)
        }
        return OCIRuntimeDiskUsage(
            containers: usage(1),
            images: usage(2),
            volumes: usage(3))
    }

    func images() async throws -> [OCIImageState] {
        []
    }

    func deleteImages(references: [String]) async throws {
        #expect(references == ["fixture"])
        pruned = true
    }

    func collectOrphanedImageContent() async throws -> UInt64 {
        collected = true
        return 8_192
    }
}
