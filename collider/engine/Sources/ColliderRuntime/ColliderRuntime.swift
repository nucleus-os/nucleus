import ColliderCore
import ColliderDownloads
import ColliderPersistence
import ColliderPlatformC
import ColliderProcess
import Foundation
import Subprocess
import Synchronization
import SystemPackage

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public struct CommandLogging: Sendable {
    public let registry: RunRegistry
    public let run: RunHandle

    public init(registry: RunRegistry, run: RunHandle) {
        self.registry = registry
        self.run = run
    }
}

public struct OCIRuntimeConfiguration: Hashable, Sendable {
    public let isolatedNetwork: String
    public let guestHome: String
    public let managedLabels: [String]
    public let managedLabelNamespace: String
    public let persistentWorkspaceOwner: String?
    public let loggerLabel: String

    public init(
        isolatedNetwork: String,
        guestHome: String,
        managedLabels: [String],
        managedLabelNamespace: String,
        persistentWorkspaceOwner: String?,
        loggerLabel: String
    ) {
        precondition(!isolatedNetwork.isEmpty)
        precondition(guestHome.hasPrefix("/"))
        precondition(!managedLabels.isEmpty)
        precondition(!managedLabelNamespace.isEmpty)
        precondition(!managedLabelNamespace.contains("="))
        precondition(persistentWorkspaceOwner?.isEmpty != true)
        precondition(!loggerLabel.isEmpty)
        self.isolatedNetwork = isolatedNetwork
        self.guestHome = guestHome
        self.managedLabels = managedLabels
        self.managedLabelNamespace = managedLabelNamespace
        self.persistentWorkspaceOwner = persistentWorkspaceOwner
        self.loggerLabel = loggerLabel
    }

    public static let engineDefault = OCIRuntimeConfiguration(
        isolatedNetwork: "collider-internal",
        guestHome: "/home/collider",
        managedLabels: ["dev.collider.managed=true"],
        managedLabelNamespace: "dev.collider",
        persistentWorkspaceOwner: nil,
        loggerLabel: "dev.collider.apple-container")
}

public actor ColliderRuntime {
    let logging: CommandLogging?
    let downloads: ColliderDownloads
    var taskOutputPresentation: TaskOutputPresentation?
    let taskOutputObserver: TaskOutputObserver
    public let cancellation: RuntimeCancellation
    let ociConfiguration: OCIRuntimeConfiguration
    /// Overridable so a test can reach the bound without waiting for it.
    let outputSilenceBound: Duration
    let ociBackend: (any OCIRuntimeBackend)?
    /// Reads the container store without the service that writes it.
    ///
    /// Separate from the backend because inspection and mutation have
    /// different requirements. Mutation needs the service, which runs in one
    /// account's launchd domain; inspection needs only the store, which is on
    /// disk and group-readable. Routing both through the backend made every
    /// preview unavailable to the account that owns the checkout.
    let ociStore: (any OCIStoreInspection)?
    public nonisolated var hasOCIStoreInspection: Bool { ociStore != nil }
    /// Whether this runtime can run containers at all.
    ///
    /// Derived rather than stored: one fact, in one place. A host with no
    /// backend is a real state -- Linux has none until its rootless backend
    /// exists -- and it is now visible as absence rather than as a backend that
    /// throws when asked anything.
    public nonisolated var hasOCIRuntimeBackend: Bool { ociBackend != nil }
    /// How native Linux actions' commands run; nil on a runtime that executes
    /// no native Linux action, which refuses one.
    let nativeLinux: NativeLinuxIsolation?
    /// The Linux role's build sandbox, when native Linux actions run in one.
    nonisolated var sandbox: BubblewrapSandbox? {
        guard case .sandbox(let sandbox) = nativeLinux else { return nil }
        return sandbox
    }

    public init(
        logging: CommandLogging? = nil,
        cancellation: RuntimeCancellation = RuntimeCancellation(),
        taskOutputObserver: TaskOutputObserver = TaskOutputObserver(),
        outputSilenceBound: Duration = defaultOutputSilenceBound,
        nativeLinux: NativeLinuxIsolation? = nil
    ) {
        self.init(
            logging: logging,
            cancellation: cancellation,
            taskOutputObserver: taskOutputObserver,
            downloadCacheRoot: defaultColliderDownloadCacheRoot(),
            ociConfiguration: .engineDefault,
            outputSilenceBound: outputSilenceBound,
            ociBackend: nil,
            ociStore: nil,
            nativeLinux: nativeLinux)
    }

    public init(
        logging: CommandLogging? = nil,
        cancellation: RuntimeCancellation = RuntimeCancellation(),
        taskOutputObserver: TaskOutputObserver = TaskOutputObserver(),
        downloadCacheRoot: FilePath,
        ociConfiguration: OCIRuntimeConfiguration,
        outputSilenceBound: Duration = defaultOutputSilenceBound,
        ociBackend: (any OCIRuntimeBackend)? = nil,
        ociStore: (any OCIStoreInspection)? = nil,
        nativeLinux: NativeLinuxIsolation? = nil
    ) {
        self.logging = logging
        self.outputSilenceBound = outputSilenceBound
        self.taskOutputObserver = taskOutputObserver
        downloads = ColliderDownloads(cacheRoot: downloadCacheRoot)
        self.cancellation = cancellation
        self.ociConfiguration = ociConfiguration
        self.ociBackend = ociBackend
        self.ociStore = ociStore
        self.nativeLinux = nativeLinux
    }

    /// The container store reader, or a failure that says it is missing.
    func requireOCIStore() throws -> any OCIStoreInspection {
        guard let ociStore else { throw OCIExecutorFailure.noRuntimeBackend }
        return ociStore
    }

    public func ociExecutionLiveness() async -> OCIExecutionLiveness {
        guard let ociStore else { return .idle }
        return await ociStore.executionLiveness()
    }

    /// What the store holds, read from the store.
    ///
    /// These shadow the backend's answers deliberately: the same questions,
    /// answered without the service, so a preview is available to whoever asks
    /// rather than only to the account that runs builds.
    public func storedOCIPersistentWorkspaces() async throws
        -> [OCIPersistentWorkspaceState]
    {
        try await requireOCIStore().persistentWorkspaces(configuration: ociConfiguration)
    }

    public func storedOCIContainers() async throws -> [OCIContainerState] {
        try await requireOCIStore().containers()
    }

    public func storedOCIImages() async throws -> [OCIImageState] {
        try await requireOCIStore().images()
    }

    public func storedOrphanedOCIImageContent() async throws -> OCIOrphanedImageContent {
        try await requireOCIStore().orphanedImageContent()
    }

    public func storedOCIInfrastructureImages() async throws
        -> OCIInfrastructureImages
    {
        try await requireOCIStore().infrastructureImages()
    }

    public func storedOCIDiskUsage() async throws -> OCIRuntimeDiskUsage {
        try await requireOCIStore().diskUsage(configuration: ociConfiguration)
    }

    /// The container backend, or a failure that says it is missing.
    ///
    /// A caller that can proceed without containers asks `hasOCIRuntimeBackend`
    /// first; this is for the ones that cannot.
    func requireOCIBackend() throws -> any OCIRuntimeBackend {
        guard let ociBackend else { throw OCIExecutorFailure.noRuntimeBackend }
        return ociBackend
    }

    public func ociRuntimeHealth() async throws -> OCIRuntimeHealth {
        try await requireOCIBackend().health()
    }

    public func ociRuntimeNetwork(
        named name: String
    ) async throws -> OCIRuntimeNetworkState {
        try await requireOCIBackend().network(named: name)
    }

    public func ociRuntimeDiskUsage() async throws -> OCIRuntimeDiskUsage {
        try await requireOCIBackend().diskUsage(configuration: ociConfiguration)
    }

    public func ociImages() async throws -> [OCIImageState] {
        try await requireOCIBackend().images()
    }

    public func deleteOCIImages(references: [String]) async throws {
        try await requireOCIBackend().deleteImages(references: references)
    }

    public func collectOrphanedOCIImageContent() async throws -> UInt64 {
        try await requireOCIBackend().collectOrphanedImageContent()
    }

    public func ociInfrastructureImages() async throws -> OCIInfrastructureImages {
        try await requireOCIBackend().infrastructureImages()
    }

    public func ociContainers() async throws -> [OCIContainerState] {
        try await requireOCIBackend().containers()
    }

    public func deleteOCIContainer(named name: String) async throws {
        try await requireOCIBackend().deleteContainer(named: name)
    }

    public func ociPersistentWorkspaces() async throws
        -> [OCIPersistentWorkspaceState]
    {
        try await requireOCIBackend().persistentWorkspaces(configuration: ociConfiguration)
    }

    public func deleteOCIPersistentWorkspace(named name: String) async throws {
        try await requireOCIBackend().deletePersistentWorkspace(
            named: name,
            configuration: ociConfiguration)
    }

    public func reclaimOCIPersistentWorkspace(
        _ workspace: PersistentWorkspaceDeclaration,
        imageReference: String
    ) async throws {
        try await requireOCIBackend().reclaimPersistentWorkspace(
            workspace,
            imageReference: imageReference,
            configuration: ociConfiguration,
            cancellation: cancellation)
    }

    public func execute(_ command: CommandSpec) async throws -> CommandResult {
        try await execute(command, stage: nil, operationName: nil, onStarted: nil)
    }

    @discardableResult
    public func execute<Action: ColliderAction>(
        _ action: Action
    ) async throws -> TaskExecutionObservations {
        try await execute(try AnyColliderAction(action), stage: nil)
    }

    func execute(
        _ action: AnyColliderAction,
        stage: TaskID?
    ) async throws -> TaskExecutionObservations {
        let recordedObservations = Mutex(TaskExecutionObservations())
        let downloadProgress = downloadProgressRecorder(stage: stage)
        let context = ActionContext(
            files: actionFileSystem().scoped(to: action.requirements.effects),
            cancellation: ActionCancellation {
                try Task.checkCancellation()
            },
            logger: ActionLogger { message in
                guard let logging = self.logging, let stage else { return }
                try await logging.registry.appendLog(
                    Array((message + "\n").utf8),
                    stage: stage,
                    in: logging.run)
            },
            commands: ActionCommandExecutor { command in
                try await self.execute(
                    try self.sandboxed(command, requirements: action.requirements),
                    stage: stage,
                    operationName: action.kind.rawValue)
            },
            downloads: ActionDownloader { specification, path in
                try await self.downloads.download(
                    specification,
                    to: path,
                    progress: downloadProgress)
            },
            containers: ActionContainerExecutor(
                prepareImage: { preparation in
                    try await self.prepareOCIImage(preparation, stage: stage)
                },
                run: { execution in
                    let outcome = try await self.executeOCI(
                        execution,
                        stage: stage,
                        operationName: action.kind.rawValue)
                    let result = outcome.result
                    let imageIdentifier = try String(
                        contentsOfFile: execution.imageID.string,
                        encoding: .utf8)
                    guard
                        let labelledDigest = validOCIImageDigest(
                            in: imageIdentifier),
                        let imageDigest = ArtifactDigest(
                            sha256Hex: String(
                                labelledDigest.dropFirst("sha256:".count)))
                    else {
                        throw RuntimeFailure.invalidOutput(
                            "builder image ID is missing or invalid")
                    }
                    recordedObservations.withLock {
                        $0.containerExecutions.append(
                            OCIExecutionObservation(
                                imageDigest: imageDigest,
                                executionPlatform: execution.executionPlatform,
                                artifactTarget: execution.artifactTarget,
                                userPolicy: execution.userPolicy,
                                capabilityPolicy: execution.capabilityPolicy,
                                privilegePolicy: execution.privilegePolicy,
                                processFilesystemPolicy:
                                    execution.processFilesystemPolicy,
                                executableRequirements:
                                    execution.executableRequirements,
                                resourceLimits: execution.resourceLimits,
                                status: result.status,
                                timings: outcome.timings))
                    }
                    return result
                }
            ).scoped(to: action.requirements),
            observations: ActionObservationRecorder(
                record: { observation in
                    recordedObservations.withLock {
                        $0.actionStages.append(observation)
                    }
                },
                recordTestCases: { testCases in
                    recordedObservations.withLock {
                        $0.testCases.append(contentsOf: testCases)
                    }
                },
                recordDiscoveredInputs: { paths in
                    recordedObservations.withLock {
                        $0.discoveredInputs.append(contentsOf: paths.map(\.string))
                    }
                })
        )
        try await action.execute(in: context)
        return recordedObservations.withLock { $0 }
    }

    public func download(
        _ specification: DownloadSpec,
        to candidate: FilePath
    ) async throws {
        try await downloads.download(
            specification,
            to: candidate,
            progress: downloadProgressRecorder(stage: nil))
    }

    private func downloadProgressRecorder(
        stage: TaskID?
    ) -> @Sendable (DownloadProgress) -> Void {
        guard let logging else { return { _ in } }
        return { progress in
            Task {
                try? await logging.registry.record(
                    .download(
                        DownloadEvent(
                            task: stage,
                            digest: progress.digest,
                            receivedBytes: progress.receivedBytes,
                            expectedBytes: progress.expectedBytes)),
                    in: logging.run)
            }
        }
    }

    /// `command` as a native Linux action runs it: inside the sandbox, after
    /// creating the directories the sandbox binds, or as it is inside an
    /// enclosing build.
    nonisolated func sandboxed(
        _ command: CommandSpec,
        requirements: ActionRequirements
    ) throws -> CommandSpec {
        guard BubblewrapSandbox.applies(to: requirements) else { return command }
        let sandbox: BubblewrapSandbox
        switch nativeLinux {
        case .sandbox(let configured): sandbox = configured
        case .enclosingBuild: return command
        case nil: throw RuntimeFailure.noBuildSandbox
        }
        let exists = { (path: FilePath) in FileManager.default.fileExists(atPath: path.string) }
        for directory in sandbox.preparedDirectories(for: requirements, exists: exists) {
            try FileManager.default.createDirectory(
                atPath: directory.string, withIntermediateDirectories: true)
        }
        return sandbox.wrapping(command, requirements: requirements, exists: exists)
    }

    public func shutdown() async {
        await downloads.shutdown()
    }

    public func execute(
        _ command: CommandSpec,
        stage: TaskID?,
        operationName: String? = nil,
        onStarted: (@Sendable (Int32) async -> Void)? = nil
    ) async throws -> CommandResult {
        let context = await operationContext(
            for: command,
            stage: stage,
            operationName: operationName)
        if let logging {
            try? await logging.registry.record(
                .operation(.started(context)),
                in: logging.run)
        }
        let process = CommandProcessCancellation()
        let operation = Task {
            try await self.executeRegistered(
                command,
                stage: stage,
                onStarted: onStarted,
                process: process)
        }
        let shutdown = Mutex<Task<Void, Never>?>(nil)
        let beginShutdown: @Sendable () -> Void = {
            shutdown.withLock { task in
                guard task == nil else { return }
                task = Task {
                    process.requestTermination()
                    await waitForProcessCompletion(
                        process.completion,
                        gracePeriod: .seconds(2))
                    operation.cancel()
                    _ = try? await operation.value
                }
            }
        }
        let registration = await cancellation.register(beginShutdown)
        do {
            let result = try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: {
                beginShutdown()
            }.recordingExecutionContext(context)
            try Task.checkCancellation()
            await cancellation.unregister(registration)
            if let logging {
                try? await logging.registry.record(
                    .operation(
                        .finished(
                            OperationResult(
                                context: context,
                                status: result.status,
                                signal: result.signal,
                                timedOut: result.timedOut))),
                    in: logging.run)
            }
            return result
        } catch {
            beginShutdown()
            if let task = shutdown.withLock({ $0 }) {
                await task.value
            }
            await cancellation.unregister(registration)
            let failure = executionFailure(
                error,
                context: context)
            if let logging {
                try? await logging.registry.record(
                    .operation(.failed(failure)),
                    in: logging.run)
            }
            if error is CancellationError { throw error }
            throw failure
        }
    }

    private func operationContext(
        for command: CommandSpec,
        stage: TaskID?,
        operationName: String?
    ) async -> OperationContext {
        let arguments = commandArguments(command)
        let logPath: String?
        if let logging, let stage {
            logPath = await logging.registry.stageLogPath(
                for: stage,
                in: logging.run
            ).string
        } else {
            logPath = nil
        }
        return OperationContext(
            task: stage,
            operation: operationName ?? arguments.first ?? "command",
            command: CredentialScrubber.command(arguments),
            invocation: CredentialScrubber.renderedCommand(arguments),
            workingDirectory: command.workingDirectory.string,
            logPath: logPath)
    }

    private func executionFailure(
        _ error: any Error,
        context: OperationContext
    ) -> ExecutionFailure {
        if let failure = error as? ExecutionFailure {
            return failure.addingContext(
                task: context.task,
                logPath: context.logPath)
        }
        return ExecutionFailure(
            task: context.task,
            operation: context.operation,
            command: context.command,
            invocation: context.invocation,
            workingDirectory: context.workingDirectory,
            logPath: context.logPath,
            reason: String(describing: error))
    }

    public nonisolated func actionFileSystem() -> ActionFileSystem {
        let inspect:
            @Sendable (
                FilePath, Bool
            ) throws -> ActionFileSystem.Metadata? = { path, followTargetSymlink in
                let value: Stat
                do {
                    value = try path.stat(
                        followTargetSymlink: followTargetSymlink)
                } catch let error as Errno {
                    guard error == Errno.noSuchFileOrDirectory else {
                        throw error
                    }
                    return nil
                }
                let type: ActionFileSystem.FileType =
                    switch value.type {
                    case .regular: .regular
                    case .directory: .directory
                    case .symbolicLink: .symbolicLink
                    default: .other
                    }
                let permissions = UInt16(truncatingIfNeeded: value.permissions.rawValue)
                return ActionFileSystem.Metadata(
                    type: type,
                    ownerExecutable: permissions & 0o100 != 0,
                    size: UInt64(max(0, value.size)),
                    permissions: permissions)
            }
        return ActionFileSystem(
            metadata: { path in
                try inspect(path, true)
            },
            metadataNoFollow: { path in
                try inspect(path, false)
            },
            contentsEqual: { first, second in
                let firstResolved = URL(fileURLWithPath: first.string)
                    .resolvingSymlinksInPath().path
                let secondResolved = URL(fileURLWithPath: second.string)
                    .resolvingSymlinksInPath().path
                return FileManager.default.contentsEqual(
                    atPath: firstResolved,
                    andPath: secondResolved)
            },
            createDirectory: { path in
                try FileManager.default.createDirectory(
                    atPath: path.string,
                    withIntermediateDirectories: true)
            },
            copy: { source, destination in
                let resolved = URL(fileURLWithPath: source.string)
                    .resolvingSymlinksInPath().path
                try DurableFile.copy(
                    from: FilePath(resolved),
                    to: destination)
            },
            copyTree: { source, destination in
                let resolved = URL(fileURLWithPath: source.string)
                    .resolvingSymlinksInPath()
                try FileManager.default.createDirectory(
                    at: URL(
                        fileURLWithPath: destination.removingLastComponent().string),
                    withIntermediateDirectories: true)
                // Contents and modes, never the source's access-control list:
                // a tree staged out of the checkout would otherwise carry the
                // rule that denies the executing identity from deleting it.
                guard
                    unsafe collider_copy_tree_without_acl(
                        resolved.path, destination.string) == 0
                else {
                    throw Errno(rawValue: errno)
                }
            },
            read: { path in
                Array(try Data(contentsOf: URL(fileURLWithPath: path.string)))
            },
            readPrefix: { path, count in
                let handle = try FileHandle(
                    forReadingFrom: URL(fileURLWithPath: path.string))
                defer { try? handle.close() }
                return Array(try handle.read(upToCount: count) ?? Data())
            },
            readSymbolicLink: { path in
                try FileManager.default.destinationOfSymbolicLink(
                    atPath: path.string)
            },
            remove: { path in
                guard (try? path.stat(followTargetSymlink: false)) != nil else {
                    return
                }
                try RemovalDenial.removeTree(path)
            },
            move: { source, destination in
                try FileManager.default.moveItem(
                    atPath: source.string,
                    toPath: destination.string)
            },
            normalizeTimestamps: { root, seconds in
                let stamp = Date(timeIntervalSince1970: TimeInterval(seconds))
                guard let walker = FileManager.default.enumerator(atPath: root.string)
                else { return }
                var paths: [String] = [root.string]
                while let entry = walker.nextObject() as? String {
                    paths.append(root.appending(entry).string)
                }
                // Deepest first, so setting a directory's own time is not
                // undone by writing something inside it afterwards.
                for path in paths.sorted(by: { $0.count > $1.count }) {
                    guard
                        (try? FileManager.default.attributesOfItem(atPath: path))?[.type]
                            as? FileAttributeType != .typeSymbolicLink
                    else { continue }
                    try? FileManager.default.setAttributes(
                        [.modificationDate: stamp],
                        ofItemAtPath: path)
                }
            },
            listDirectory: { root in
                let names = try FileManager.default.contentsOfDirectory(
                    atPath: root.string)
                return try names.compactMap { name -> ActionFileSystem.Entry? in
                    let path = root.appending(name)
                    guard let metadata = try inspect(path, false) else { return nil }
                    return ActionFileSystem.Entry(
                        path: path,
                        relativePath: name,
                        metadata: metadata)
                }
            },
            listRecursively: { root in
                guard
                    let enumerator = FileManager.default.enumerator(
                        atPath: root.string)
                else { return [] }
                return try enumerator.compactMap { value -> ActionFileSystem.Entry? in
                    guard let relative = value as? String else { return nil }
                    let path = root.appending(relative)
                    guard let metadata = try inspect(path, false) else { return nil }
                    return ActionFileSystem.Entry(
                        path: path,
                        relativePath: relative,
                        metadata: metadata)
                }
            },
            digestFile: { try ArtifactHasher.digest(file: $0) },
            digestTree: {
                try ArtifactHasher.digest(tree: $0, excluding: $1)
            },
            publishGeneration: {
                try GenerationPublisher.publish(
                    candidate: $0,
                    generation: $1,
                    active: $2)
            },
            pruneDirectories: { try DirectoryLifecycle.prune($0) },
            replaceSymlink: { path, target in
                try DirectoryLifecycle.activate(target: target, link: path)
            },
            setPermissions: { path, permissions in
                try FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: permissions)],
                    ofItemAtPath: path.string)
            },
            write: { bytes, path in
                try DurableFile.write(Data(bytes), to: path)
            })
    }

    private func executeRegistered(
        _ command: CommandSpec,
        stage: TaskID?,
        onStarted: (@Sendable (Int32) async -> Void)?,
        process: CommandProcessCancellation
    ) async throws -> CommandResult {
        let silence = OutputSilence()
        return try await withThrowingTaskGroup(
            of: TimedExecutionOutcome.self,
            returning: CommandResult.self
        ) { group in
            group.addTask {
                do {
                    let result = try await self.executeWithoutTimeout(
                        command,
                        stage: stage,
                        onStarted: onStarted,
                        process: process,
                        silence: silence)
                    process.finished()
                    return .command(.success(result))
                } catch {
                    process.finished()
                    return .command(.failure(RuntimeExecutionFailure(error)))
                }
            }
            if let timeout = command.timeoutNanoseconds {
                group.addTask {
                    try await ContinuousClock().sleep(for: .nanoseconds(Int64(timeout)))
                    return .deadline
                }
            }
            group.addTask {
                await silence.awaitSilence(self.outputSilenceBound)
                return .silent
            }
            var silenceExceeded = false
            while let next = try await group.next() {
                switch next {
                case .command(let outcome):
                    group.cancelAll()
                    // A command stopped for silence reports that rather than the
                    // signal it was stopped with, which describes the stopping
                    // and not the reason for it.
                    if silenceExceeded {
                        throw RuntimeFailure.outputSilenceExceeded(self.outputSilenceBound)
                    }
                    switch outcome {
                    case .success(let result):
                        return result
                    case .failure(let failure):
                        throw failure.underlying
                    }
                case .deadline:
                    process.requestTermination()
                    await waitForProcessCompletion(
                        process.completion,
                        gracePeriod: .seconds(2))
                    group.cancelAll()
                    return CommandResult(status: 0, timedOut: true)
                case .silent:
                    // Terminating closes the descriptors the read is waiting on,
                    // including any a left-behind process still holds, so the
                    // command task finishes on its own and its partial output is
                    // written before this reports why it stopped.
                    process.requestTermination()
                    await waitForProcessCompletion(
                        process.completion,
                        gracePeriod: .seconds(2))
                    silenceExceeded = true
                }
            }
            throw RuntimeFailure.outputSilenceExceeded(self.outputSilenceBound)
        }
    }

    private func executeWithoutTimeout(
        _ command: CommandSpec,
        stage: TaskID?,
        onStarted: (@Sendable (Int32) async -> Void)?,
        process: CommandProcessCancellation,
        silence: OutputSilence
    ) async throws -> CommandResult {
        let presentation: TaskOutputPresentation? =
            switch command.input {
            case .terminal: .raw
            case .none, .bytes: taskOutputPresentation
            }
        let command =
            if let presentation {
                command.withOutput(
                    presentation.output(for: command.output))
            } else {
                command
            }
        let executable: Subprocess.Executable =
            switch command.executable {
            case .named(let name): .name(name)
            case .operationalNamed(let name): .name(name)
            case .path(let path): .path(.init(path.string))
            case .artifact(let reference): .path(.init(reference.path.string))
            case .taskOutput(let path): .path(.init(path.string))
            }
        let environment = Subprocess.Environment.custom(
            try ChildProcessEnvironment.validated(command.environment))
        var platform = Subprocess.PlatformOptions()
        #if !os(Windows)
        platform.processGroupID = command.output == .terminal ? nil : 0
        platform.teardownSequence = [
            .gracefulShutDown(
                toProcessGroup: command.output != .terminal,
                allowedDurationToNextStep: .seconds(2))
        ]
        #endif

        switch command.input {
        case .none:
            return try await execute(
                command,
                executable: executable,
                environment: environment,
                platform: platform,
                input: NoInput.none,
                stage: stage,
                onStarted: onStarted,
                process: process,
                silence: silence)
        case .terminal:
            return try await execute(
                command,
                executable: executable,
                environment: environment,
                platform: platform,
                input: FileDescriptorInput.currentStandardInput,
                stage: stage,
                onStarted: onStarted,
                process: process,
                silence: silence)
        case .bytes(let bytes):
            return try await execute(
                command,
                executable: executable,
                environment: environment,
                platform: platform,
                input: ArrayInput.array(bytes),
                stage: stage,
                onStarted: onStarted,
                process: process,
                silence: silence)
        }
    }

    private func execute<Input: InputProtocol>(
        _ command: CommandSpec,
        executable: Subprocess.Executable,
        environment: Subprocess.Environment,
        platform: Subprocess.PlatformOptions,
        input: consuming Input,
        stage: TaskID?,
        onStarted: (@Sendable (Int32) async -> Void)?,
        process: CommandProcessCancellation,
        silence: OutputSilence
    ) async throws -> CommandResult {
        if command.output == .terminal {
            taskOutputObserver.terminalWillBegin()
            defer { taskOutputObserver.terminalDidEnd() }
            let result = try await Subprocess.run(
                executable,
                arguments: Arguments(command.arguments),
                environment: environment,
                workingDirectory: .init(command.workingDirectory.string),
                platformOptions: platform,
                input: input,
                output: .currentStandardOutput,
                error: .currentStandardError
            ) { execution in
                process.started(
                    processIdentifier: execution.processIdentifier.value,
                    processGroup: false)
                await onStarted?(execution.processIdentifier.value)
            }
            return CommandResult(
                status: statusCode(result.terminationStatus),
                signal: signalCode(result.terminationStatus))
        }

        return try await executeStreaming(
            command,
            executable: executable,
            environment: environment,
            platform: platform,
            input: input,
            logging: logging,
            stage: stage,
            onStarted: onStarted,
            process: process,
            silence: silence)
    }

    private func executeStreaming<Input: InputProtocol>(
        _ command: CommandSpec,
        executable: Subprocess.Executable,
        environment: Subprocess.Environment,
        platform: Subprocess.PlatformOptions,
        input: consuming Input,
        logging: CommandLogging?,
        stage: TaskID?,
        onStarted: (@Sendable (Int32) async -> Void)?,
        process: CommandProcessCancellation,
        silence: OutputSilence
    ) async throws -> CommandResult {
        let file: FilePath? =
            switch command.output {
            case .file(let path): path
            default: nil
            }
        let sink = try CommandOutputSink(
            logging: logging,
            stage: stage,
            file: file,
            presentation: taskOutputPresentation ?? .verbose,
            observer: taskOutputObserver)
        let commandResult: CommandResult
        do {
            switch command.output {
            case .combined(let limit):
                let result = try await Subprocess.run(
                    executable,
                    arguments: Arguments(command.arguments),
                    environment: environment,
                    workingDirectory: .init(command.workingDirectory.string),
                    platformOptions: platform,
                    input: input,
                    output: .sequence,
                    error: .combinedWithOutput
                ) { execution in
                    process.started(
                        processIdentifier: execution.processIdentifier.value,
                        processGroup: true)
                    let registration = await self.cancellation.registerProcessGroup(
                        execution.processIdentifier.value)
                    await onStarted?(execution.processIdentifier.value)
                    do {
                        let bytes = try await collect(
                            execution.standardOutput,
                            limit: limit,
                            stream: .standardOutput,
                            sink: sink,
                            silence: silence)
                        await self.cancellation.unregisterProcessGroup(registration)
                        return bytes
                    } catch {
                        await self.cancellation.unregisterProcessGroup(registration)
                        throw error
                    }
                }
                commandResult = CommandResult(
                    status: statusCode(result.terminationStatus),
                    signal: signalCode(result.terminationStatus),
                    standardOutput: String(decoding: result.closureResult, as: UTF8.self))
            case .inherited, .logged, .file, .captured:
                let captureLimit: Int? =
                    switch command.output {
                    case .captured(let limit): limit
                    default: nil
                    }
                let result = try await Subprocess.run(
                    executable,
                    arguments: Arguments(command.arguments),
                    environment: environment,
                    workingDirectory: .init(command.workingDirectory.string),
                    platformOptions: platform,
                    input: input,
                    output: .sequence,
                    error: .sequence
                ) { execution in
                    process.started(
                        processIdentifier: execution.processIdentifier.value,
                        processGroup: true)
                    let registration = await self.cancellation.registerProcessGroup(
                        execution.processIdentifier.value)
                    await onStarted?(execution.processIdentifier.value)
                    do {
                        let bytes = try await withThrowingTaskGroup(
                            of: StreamResult.self,
                            returning: [UInt8].self
                        ) { group in
                            group.addTask {
                                StreamResult(
                                    stream: .stdout,
                                    bytes: try await collect(
                                        execution.standardOutput,
                                        limit: captureLimit,
                                        stream: .standardOutput,
                                        sink: sink,
                                        silence: silence))
                            }
                            group.addTask {
                                StreamResult(
                                    stream: .stderr,
                                    bytes: try await collect(
                                        execution.standardError,
                                        limit: nil,
                                        stream: .standardError,
                                        sink: sink,
                                        silence: silence))
                            }
                            var captured: [UInt8] = []
                            for try await result in group where result.stream == .stdout {
                                captured = result.bytes
                            }
                            return captured
                        }
                        await self.cancellation.unregisterProcessGroup(registration)
                        return bytes
                    } catch {
                        await self.cancellation.unregisterProcessGroup(registration)
                        throw error
                    }
                }
                commandResult = CommandResult(
                    status: statusCode(result.terminationStatus),
                    signal: signalCode(result.terminationStatus),
                    standardOutput: String(decoding: result.closureResult, as: UTF8.self))
            case .terminal:
                preconditionFailure("terminal commands are executed with inherited descriptors")
            }
        } catch {
            try? await sink.finish()
            throw error
        }
        try await sink.finish()
        return commandResult
    }
}

private func defaultColliderDownloadCacheRoot() -> FilePath {
    FilePath(
        FileManager.default.temporaryDirectory
            .appendingPathComponent("collider/downloads", isDirectory: true).path)
}

private func commandArguments(_ command: CommandSpec) -> [String] {
    let executable =
        switch command.executable {
        case .named(let name), .operationalNamed(let name): name
        case .path(let path): path.string
        case .artifact(let reference): reference.path.string
        case .taskOutput(let path): path.string
        }
    return [executable] + command.arguments
}

extension CommandSpec {
    fileprivate func withOutput(_ output: Output) -> CommandSpec {
        guard output != self.output else { return self }
        return CommandSpec(
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            input: input,
            output: output,
            timeoutNanoseconds: timeoutNanoseconds)
    }
}

private enum TimedExecutionOutcome: Sendable {
    case command(Result<CommandResult, RuntimeExecutionFailure>)
    case deadline
    case silent
}

private struct RuntimeExecutionFailure: Error, @unchecked Sendable {
    let underlying: any Error

    init(_ underlying: any Error) {
        self.underlying = underlying
    }
}

private final class CommandProcessCancellation: Sendable {
    private struct Target: Sendable {
        let processIdentifier: Int32
        let processGroup: Bool
    }

    private enum State: Sendable {
        case starting(terminationRequested: Bool)
        case running(Target, terminationRequested: Bool)
        case finished
    }

    private let state = Mutex<State>(.starting(terminationRequested: false))
    let completion: AsyncStream<Void>
    private let completionContinuation: AsyncStream<Void>.Continuation

    init() {
        let pair = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        completion = pair.stream
        completionContinuation = pair.continuation
    }

    func started(
        processIdentifier: Int32,
        processGroup: Bool
    ) {
        let target = Target(
            processIdentifier: processIdentifier,
            processGroup: processGroup)
        let terminate = state.withLock { state -> Bool in
            switch state {
            case .starting(let terminationRequested):
                state = .running(
                    target,
                    terminationRequested: terminationRequested)
                return terminationRequested
            case .running, .finished:
                return false
            }
        }
        if terminate {
            terminateProcess(target)
        }
    }

    func requestTermination() {
        let target = state.withLock { state -> Target? in
            switch state {
            case .starting:
                state = .starting(terminationRequested: true)
                return nil
            case .running(let target, _):
                state = .running(target, terminationRequested: true)
                return target
            case .finished:
                return nil
            }
        }
        if let target {
            terminateProcess(target)
        }
    }

    func finished() {
        let shouldFinish = state.withLock { state -> Bool in
            guard case .finished = state else {
                state = .finished
                return true
            }
            return false
        }
        if shouldFinish {
            completionContinuation.finish()
        }
    }

    private func terminateProcess(_ target: Target) {
        #if !os(Windows)
        let identifier =
            target.processGroup
            ? -target.processIdentifier
            : target.processIdentifier
        _ = kill(identifier, Signal.terminate.rawValue)
        #else
        _ = target
        #endif
    }
}

private func waitForProcessCompletion(
    _ completion: AsyncStream<Void>,
    gracePeriod: Duration
) async {
    await withTaskGroup(of: Void.self) { group in
        group.addTask {
            for await _ in completion {
                return
            }
        }
        group.addTask {
            try? await ContinuousClock().sleep(for: gracePeriod)
        }
        await group.next()
        group.cancelAll()
    }
}

private enum OutputStream: Sendable, Equatable { case stdout, stderr }

private struct StreamResult: Sendable {
    let stream: OutputStream
    let bytes: [UInt8]
}

package actor CommandOutputSink {
    let logging: CommandLogging?
    let stage: TaskID?
    let presentation: TaskOutputPresentation
    let observer: TaskOutputObserver
    var file: FileDescriptor?
    var isFinished = false

    package init(
        logging: CommandLogging?,
        stage: TaskID?,
        file path: FilePath?,
        presentation: TaskOutputPresentation,
        observer: TaskOutputObserver
    ) throws {
        self.logging = logging
        self.stage = stage
        self.presentation = presentation
        self.observer = observer
        file =
            if let path {
                try FileDescriptor.open(
                    path,
                    .writeOnly,
                    options: [.create, .truncate, .closeOnExec],
                    permissions: .ownerReadWrite)
            } else {
                nil
            }
    }

    package func write(
        _ bytes: [UInt8],
        stream: TaskOutputStream
    ) async throws {
        if let logging {
            try await logging.registry.appendLog(bytes, stage: stage, in: logging.run)
        }
        if let file {
            try file.writeAll(CredentialScrubber.bytes(bytes))
        }
        observer.output(
            .chunk(
                task: stage,
                stream: stream,
                bytes: bytes,
                presentation: presentation))
    }

    package func finish() throws {
        guard !isFinished else { return }
        isFinished = true
        observer.output(.finished(task: stage, presentation: presentation))
        guard let file else {
            return
        }
        self.file = nil
        do {
            guard collider_sync_file(file.rawValue) == 0 else {
                throw Errno(rawValue: errno)
            }
        } catch {
            try? file.close()
            throw error
        }
        try file.close()
    }
}

/// How long a task may write nothing at all before the run stops waiting on it.
///
/// A task's output is read to end of file, and end of file needs every writer
/// of the pipe to have closed it. A process that outlives the one this run
/// started -- one it forked and left behind -- holds that descriptor open, so
/// the read never ends even though the process being waited on has exited and
/// been reaped. Nothing here can observe that: an execution offers its
/// identifier and its streams, and its termination arrives as the return of the
/// very read that is stuck.
///
/// So the bound is silence rather than elapsed time. A build of any length
/// reports as it goes -- compiling, linking and resolving all print progress --
/// and one that has printed nothing for an hour has stopped rather than slowed.
/// A wall-clock bound cannot tell those apart, and the products here take hours
/// when they are healthy.
public let defaultOutputSilenceBound: Duration = .seconds(60 * 60)

private final class OutputSilence: Sendable {
    private let lastWrite = Mutex(ContinuousClock.now)

    /// Shared by every stream of one execution, because a task is only quiet
    /// when none of them is writing.
    func noteWrite() {
        lastWrite.withLock { $0 = ContinuousClock.now }
    }

    func awaitSilence(_ bound: Duration) async {
        while !Task.isCancelled {
            let idle = ContinuousClock.now - lastWrite.withLock { $0 }
            guard idle < bound else { return }
            do {
                try await ContinuousClock().sleep(for: min(bound - idle, .seconds(60)))
            } catch {
                return
            }
        }
    }
}

private func collect(
    _ sequence: SubprocessOutputSequence,
    limit: Int?,
    stream: TaskOutputStream,
    sink: CommandOutputSink,
    silence: OutputSilence?
) async throws -> [UInt8] {
    var captured: [UInt8] = []
    var exceededLimit = false
    for try await chunk in sequence {
        silence?.noteWrite()
        let bytes = unsafe chunk.withUnsafeBytes { unsafe Array($0) }
        if let limit {
            let remaining = max(0, limit - captured.count)
            if remaining > 0 {
                captured += bytes.prefix(remaining)
            }
            exceededLimit = exceededLimit || bytes.count > remaining
        }
        try await sink.write(bytes, stream: stream)
    }
    if let limit, exceededLimit {
        throw RuntimeFailure.outputLimitExceeded(limit)
    }
    return captured
}

private func statusCode(_ status: TerminationStatus) -> Int32 {
    switch status {
    case .exited(let code): code
    #if !os(Windows)
    case .signaled(let signal): 128 + signal
    #endif
    }
}

private func signalCode(_ status: TerminationStatus) -> Int32? {
    switch status {
    case .exited: nil
    #if !os(Windows)
    case .signaled(let signal): signal
    #endif
    }
}
