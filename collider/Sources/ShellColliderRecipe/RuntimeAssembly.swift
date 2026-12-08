#if os(Linux)
import ColliderCore
import Foundation
import SystemPackage

/// Assembles a relocatable Nucleus runtime prefix from built products: the
/// runtime's executables with their staged library closure, the session's host
/// integration, and build metadata, validated in place and again after a move.
/// Development runs and package publication assemble the same prefix.
struct RuntimeAssembly: Sendable {
    let products: FilePath
    let sessionPackage: FilePath
    let buildMetadata: String
    let targetArchitecture: PlatformArchitecture
    /// The sysroot the prefix is assembled from, in search order; empty for a
    /// runtime that resolves against the host it runs on.
    let targetLibraryRoots: [FilePath]
    let environment: [String: String]

    /// The executables every assembled prefix carries.
    static let executables = [
        "bin/nucleus-session",
        "libexec/NucleusSessionSupervisor",
        "libexec/NucleusConfigService",
        "libexec/NucleusControlService",
        "bin/NucleusCompositor",
        "bin/NucleusShell",
        "bin/nucleus",
        "libexec/NucleusShellPamHelper",
    ]

    /// Assembles the prefix into `candidate`, replacing whatever is there.
    /// `relocationScratch` is a sibling path the prefix is moved to and back
    /// to prove it does not depend on where it was assembled.
    func assemble(
        into candidate: FilePath,
        relocationScratch: FilePath,
        context: ActionContext
    ) async throws {
        try context.files.remove(candidate)
        for directory in [
            "bin",
            "lib",
            "libexec",
            "share/nucleus",
            "share/nucleus/host-integration/pam",
            "share/nucleus/host-integration/systemd",
            "share/nucleus/host-integration/wayland",
        ] {
            try context.files.createDirectory(candidate.appending(directory))
        }
        try await stageRuntimeELF(
            products: products,
            prefix: candidate,
            targetLibraryRoots: targetLibraryRoots,
            environment: environment,
            targetArchitecture: targetArchitecture,
            context: context)
        try await stageHostIntegration(candidate: candidate, context: context)
        try context.files.write(
            Array(buildMetadata.utf8),
            to: candidate.appending("share/nucleus/runtime-build.txt"))
        try validateStructure(candidate, files: context.files)
        try await validateRuntimeELF(
            root: candidate,
            report: candidate.appending("share/nucleus/runtime-elf-report.json"),
            targetLibraryRoots: targetLibraryRoots,
            environment: environment,
            targetArchitecture: targetArchitecture,
            context: context)
        try await validateRelocation(
            candidate: candidate,
            relocationScratch: relocationScratch,
            context: context)
    }

    private func stageHostIntegration(
        candidate: FilePath,
        context: ActionContext
    ) async throws {
        var source: [String: [UInt8]] = [:]
        for name in RuntimeHostIntegration.sourceFiles {
            source[name] = try context.files.read(sessionPackage.appending(name))
        }
        for name in ["nucleus-session", "nucleus-session-validate"] {
            try await requireSuccess(
                CommandSpec(
                    executable: .named("bash"),
                    arguments: ["-n", sessionPackage.appending(name).string],
                    workingDirectory: sessionPackage,
                    environment: environment),
                context: context)
        }

        for file in try RuntimeHostIntegration.payload(
            source: source,
            architecture: targetArchitecture)
        {
            let destination = candidate.appending(file.path)
            try context.files.write(file.bytes, to: destination)
            if file.executable {
                try context.files.setPermissions(0o755, for: destination)
            }
        }

        guard let unitBytes = source["nucleus@.service"] else {
            throw RuntimePublicationFailure("missing nucleus@.service source")
        }
        let unitTemplate = String(decoding: unitBytes, as: UTF8.self)
        let unit = candidate.appending(".nucleus-systemd-validation.service")
        let validation = RuntimeHostIntegration.render(
            unitTemplate,
            activePrefix: candidate)
        try context.files.write(Array(validation.utf8), to: unit)
        let systemdRuntime = FilePath("/tmp/nucleus-systemd-analyze")
        try context.files.remove(systemdRuntime)
        try context.files.createDirectory(systemdRuntime)
        defer { try? context.files.remove(systemdRuntime) }
        var systemdEnvironment = environment
        systemdEnvironment["XDG_RUNTIME_DIR"] = systemdRuntime.string
        try await requireSuccess(
            CommandSpec(
                executable: .named("systemd-analyze"),
                arguments: [
                    "--user", "--recursive-errors=no", "verify", unit.string,
                ],
                workingDirectory: candidate,
                environment: systemdEnvironment),
            context: context)
        try context.files.remove(unit)
    }

    private func validateStructure(
        _ candidate: FilePath,
        files: ActionFileSystem
    ) throws {
        for path in Self.executables {
            guard let metadata = try files.metadata(for: candidate.appending(path)),
                metadata.type == .regular,
                metadata.ownerExecutable
            else {
                throw RuntimePublicationFailure(
                    "runtime candidate is missing executable \(path)")
            }
        }
        for path in [
            "bin/nucleus-session-validate",
            "share/nucleus/host-integration/systemd/nucleus@.service.in",
            "share/nucleus/host-integration/wayland/nucleus.desktop.in",
            "share/nucleus/host-integration/pam/nucleus.pam.in",
            "share/nucleus/host-requirements.json",
        ] {
            guard try files.metadata(for: candidate.appending(path))?.type == .regular else {
                throw RuntimePublicationFailure(
                    "runtime candidate is missing host integration file \(path)")
            }
        }
    }

    private func validateRelocation(
        candidate: FilePath,
        relocationScratch: FilePath,
        context: ActionContext
    ) async throws {
        let relocated = relocationScratch
        try context.files.remove(relocated)
        try context.files.move(from: candidate, to: relocated)
        do {
            try await validateRuntimeELF(
                root: relocated,
                report: relocated.appending(
                    "share/nucleus/runtime-elf-report.json"),
                targetLibraryRoots: targetLibraryRoots,
                environment: environment,
                targetArchitecture: targetArchitecture,
                context: context)
            try context.files.move(from: relocated, to: candidate)
        } catch {
            try? context.files.move(from: relocated, to: candidate)
            throw error
        }
    }

    private func requireSuccess(
        _ command: CommandSpec,
        context: ActionContext
    ) async throws {
        let result = try await context.commands.execute(command)
        guard result.succeeded else {
            throw result.executionFailure(
                reason: "runtime publication command failed: \(result.standardOutput)")
        }
    }
}
#endif
