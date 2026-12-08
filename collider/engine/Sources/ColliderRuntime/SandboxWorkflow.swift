import ColliderCore
import ColliderPersistence
import Foundation
import SystemPackage

extension ColliderRuntime {
    func runSandbox(
        _ execution: SandboxExecution,
        stage: TaskID?
    ) async throws {
        let result = try await executeSandbox(execution, stage: stage)
        try result.result.requireSuccess(reason: "container command failed")
    }

    func executeSandbox(
        _ execution: SandboxExecution,
        stage: TaskID?,
        operationName: String? = nil
    ) async throws -> SandboxRuntimeExecutionOutcome {
        try validateExecutionPolicies(execution)
        let environmentRecord = try String(
            contentsOfFile: execution.environmentRecord.string,
            encoding: .utf8
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        guard hostEnvironmentDigest(in: environmentRecord) != nil else {
            throw RuntimeFailure.invalidOutput(
                "builder image ID is missing or invalid")
        }
        guard execution.workingDirectory.hasPrefix("/"),
            !execution.hostname.isEmpty,
            !execution.command.isEmpty
        else {
            throw RuntimeFailure.invalidOutput(
                "invalid Sandbox execution contract")
        }

        // The sandbox mounts a private tmpfs at /tmp and at the execution's
        // HOME, so no mount may reach either.
        let reservedTargets =
            [FilePath("/tmp")] + (execution.sandboxEnvironment["HOME"].map { [FilePath($0)] } ?? [])
        var bindTargets: [(path: FilePath, isReadOnly: Bool)] = []
        var persistentTargets: [(path: FilePath, isReadOnly: Bool)] = []
        func normalizedMountTarget(_ rawTarget: String) throws -> FilePath {
            let target = FilePath(rawTarget).lexicallyNormalized()
            guard rawTarget.hasPrefix("/"), rawTarget != "/",
                !rawTarget.split(separator: "/").contains(".."),
                target.string == rawTarget,
                !reservedTargets.contains(where: { $0.overlaps(target) })
            else {
                throw RuntimeFailure.invalidOutput(
                    "invalid, duplicate, or overlapping Sandbox mount: \(rawTarget)")
            }
            return target
        }
        for mount in execution.mounts {
            let target = try normalizedMountTarget(mount.target)
            guard
                !bindTargets.contains(where: {
                    $0.path == target
                        || ($0.path.overlaps(target)
                            && (!$0.isReadOnly || !mount.isReadOnly))
                })
            else {
                throw RuntimeFailure.invalidOutput(
                    "invalid, duplicate, or overlapping Sandbox mount: \(mount.target)")
            }
            bindTargets.append((target, mount.isReadOnly))
            if !mount.isReadOnly {
                try FileManager.default.createDirectory(
                    atPath: mount.source.string,
                    withIntermediateDirectories: true)
            } else if !FileManager.default.fileExists(atPath: mount.source.string) {
                throw RuntimeFailure.invalidOutput(
                    "read-only Sandbox input is missing: \(mount.source)")
            }
        }
        for mount in execution.persistentWorkspaceMounts {
            let target = try normalizedMountTarget(mount.target)
            let isReadOnly = mount.access == .readOnly
            guard
                !bindTargets.contains(where: {
                    guard $0.path.overlaps(target) else { return false }
                    if $0.path == target { return true }
                    // The inner mount hides part of the outer one, which is
                    // safe only when nothing writes the outer through the
                    // region now hidden. Either may be the inner: a writable
                    // output workspace can sit inside a read-only source, and
                    // a read-only tree inside that same source. Requiring the
                    // workspace to be the inner one rejects the second
                    // arrangement outright.
                    if target.string.hasPrefix($0.path.string + "/") {
                        return !$0.isReadOnly
                    }
                    return !isReadOnly
                }),
                !persistentTargets.contains(where: { existing in
                    guard existing.path.overlaps(target) else { return false }
                    if existing.path == target { return true }
                    if target.string.hasPrefix(existing.path.string + "/") {
                        return !existing.isReadOnly
                    }
                    return !isReadOnly
                })
            else {
                throw RuntimeFailure.invalidOutput(
                    "invalid, duplicate, or overlapping Sandbox mount: \(mount.target)")
            }
            persistentTargets.append((target, isReadOnly))
        }

        let output =
            taskOutputPresentation?.output(for: execution.output)
            ?? execution.output
        let command = CredentialScrubber.command(execution.command)
        let logPath: String?
        if let logging, let stage {
            logPath = await logging.registry.stageLogPath(
                for: stage,
                in: logging.run
            ).string
        } else {
            logPath = nil
        }
        let context = OperationContext(
            task: stage,
            operation: operationName ?? "container command",
            command: command,
            invocation: CredentialScrubber.renderedCommand(command),
            workingDirectory: execution.workingDirectory,
            logPath: logPath)
        if let logging {
            try? await logging.registry.record(
                .operation(.started(context)),
                in: logging.run)
        }
        do {
            let outcome =
                if let sandbox, let layout = sandbox.sandboxLayout {
                    try await executeInSandbox(
                        execution, sandbox: sandbox, layout: layout, output: output,
                        stage: stage, operationName: operationName)
                } else {
                    throw SandboxExecutorFailure.noRuntimeBackend
                }
            let result = outcome.result.recordingExecutionContext(context)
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
            return SandboxRuntimeExecutionOutcome(
                result: result,
                timings: outcome.timings)
        } catch {
            let failure =
                if let structured = error as? ExecutionFailure {
                    structured.addingContext(task: stage, logPath: logPath)
                } else {
                    ExecutionFailure(
                        task: stage,
                        operation: context.operation,
                        command: command,
                        invocation: context.invocation,
                        workingDirectory: context.workingDirectory,
                        logPath: logPath,
                        reason: String(describing: error))
                }
            if let logging {
                try? await logging.registry.record(
                    .operation(.failed(failure)),
                    in: logging.run)
            }
            if error is CancellationError { throw error }
            throw failure
        }
    }
}

extension ColliderRuntime {
    /// A container execution on the linux-x86_64 role: the same process, run
    /// in the build sandbox against the image layout the host provides.
    func executeInSandbox(
        _ execution: SandboxExecution,
        sandbox: BubblewrapSandbox,
        layout: LinuxSandboxLayout,
        output: CommandSpec.Output,
        stage: TaskID?,
        operationName: String?
    ) async throws -> SandboxRuntimeExecutionOutcome {
        for directory in sandbox.preparedDirectories(for: execution) {
            try FileManager.default.createDirectory(
                atPath: directory.string, withIntermediateDirectories: true)
        }
        let start = ContinuousClock.now
        let result = try await execute(
            CommandSpec(
                executable: .path(sandbox.executable),
                arguments: sandbox.arguments(for: execution, layout: layout) {
                    FileManager.default.fileExists(atPath: $0.string)
                },
                workingDirectory: execution.hostWorkingDirectory,
                environment: [:],
                output: output),
            stage: stage,
            operationName: operationName)
        let elapsed = ContinuousClock.now - start
        let nanoseconds = UInt64(
            elapsed.components.seconds * 1_000_000_000
                + elapsed.components.attoseconds / 1_000_000_000)
        return SandboxRuntimeExecutionOutcome(
            result: result,
            timings: SandboxExecutionTimings(
                configurationDurationNanoseconds: 0,
                creationDurationNanoseconds: 0,
                bootstrapDurationNanoseconds: 0,
                processDurationNanoseconds: nanoseconds,
                cleanupDurationNanoseconds: 0,
                totalDurationNanoseconds: nanoseconds))
    }
}

func hostEnvironmentDigest(in identifier: String) -> String? {
    let digest = identifier.split(whereSeparator: \.isNewline).last.map(String.init)
    guard let digest, digest.hasPrefix("sha256:"), digest.count == 71 else {
        return nil
    }
    return digest
}

/// One sandboxed execution's result and how long it took.
public struct SandboxRuntimeExecutionOutcome: Sendable {
    public let result: CommandResult
    public let timings: SandboxExecutionTimings

    public init(result: CommandResult, timings: SandboxExecutionTimings) {
        self.result = result
        self.timings = timings
    }
}
