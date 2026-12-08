import ColliderCore
import Foundation
import SystemPackage

/// Read-only planning services with planning-local memoization. The provider is
/// confined to one synchronous planning operation; only its durable digest
/// metadata index is published after a complete plan is produced.
package final class PlanningInputProvider: @unchecked Sendable {
    private let digests: PlanningArtifactDigestCache
    private var tools: [String: ToolIdentitySnapshot] = [:]

    package init(digestIndex: FilePath) {
        digests = PlanningArtifactDigestCache(persistentFile: digestIndex)
    }

    package var hashingDurationNanoseconds: UInt64 {
        digests.hashingDurationNanoseconds
    }

    package func digest(bytes: [UInt8]) -> ArtifactDigest {
        ArtifactHasher.digest(bytes: bytes)
    }

    package func digest(file path: FilePath) throws -> ArtifactDigest {
        try naming(path) { try digests.digest(file: path) }
    }

    package func digest(tree path: FilePath) throws -> ArtifactDigest {
        try naming(path) { try digests.digest(tree: path) }
    }

    /// Runs `body`, naming `path` in any system error it throws: a planning
    /// input that cannot be read is reported by what it is.
    private func naming<T>(_ path: FilePath, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as PersistenceFailure {
            throw error
        } catch {
            throw PersistenceFailure.invalidPath("cannot read planning input \(path): \(error)")
        }
    }

    package func digest(artifact reference: ArtifactReference) throws -> ArtifactDigest {
        let path = reference.path
        let metadata = try naming(path) {
            try path.stat(followTargetSymlink: reference.validation != .symlink)
        }
        var encoder = IdentityEncoder()
        encoder.append(metadata.permissions.contains(.ownerExecute))
        switch metadata.type {
        case .regular:
            encoder.append("file")
            encoder.append(digest: try digest(file: path))
        case .directory:
            encoder.append("directory")
            encoder.append(digest: try digest(tree: path))
        case .symbolicLink:
            encoder.append("symlink")
            encoder.append(try FileManager.default.destinationOfSymbolicLink(atPath: path.string))
        default:
            throw PersistenceFailure.invalidPath("unsupported artifact content at \(path)")
        }
        return .sha256(encoder.bytes)
    }

    package func digest(sourceCheckout path: FilePath) async throws -> ArtifactDigest {
        do {
            return try await digests.digest(sourceCheckout: path)
        } catch let error as PersistenceFailure {
            throw error
        } catch {
            throw PersistenceFailure.invalidPath(
                "cannot read planning source checkout \(path): \(error)")
        }
    }

    package func digest(
        sourceCheckoutClosure paths: [FilePath]
    ) async throws -> ArtifactDigest {
        try await digests.digest(sourceCheckoutClosure: paths)
    }

    /// Every source closure planning read, and the identity each had when it
    /// was read. This is what a run revalidates against.
    package var plannedSourceClosures: [PlannedSourceClosure] {
        digests.plannedSourceClosures
    }

    package func semanticToolIdentity(
        _ executable: CommandSpec.Executable,
        environment: [String: String]
    ) throws -> ToolIdentitySnapshot {
        let cacheKey =
            String(describing: executable) + "\u{0}" + (environment["PATH"] ?? "")
        if let cached = tools[cacheKey] {
            return cached
        }
        let path: FilePath
        switch executable {
        case .path(let value):
            path = value
        case .artifact(let reference):
            throw PersistenceFailure.invalidPlanningTool(
                "typed task-produced executable is identified by its producer: "
                    + "\(reference.path)")
        case .taskOutput(let value):
            throw PersistenceFailure.invalidPlanningTool(
                "task-produced executable cannot be declared as an external tool: \(value)")
        case .operationalNamed(let name):
            throw PersistenceFailure.invalidPlanningTool(
                "operational executable cannot be declared as a semantic tool: \(name)")
        case .named(let name):
            guard let resolved = resolveExecutable(name, path: environment["PATH"]) else {
                throw PersistenceFailure.toolNotFound(name)
            }
            path = FilePath(
                URL(fileURLWithPath: resolved.string).resolvingSymlinksInPath().path)
        }
        let snapshot = ToolIdentitySnapshot(
            path: path,
            digest: try appleDeveloperToolDigest(path, environment: environment)
                ?? digests.digest(file: path))
        tools[cacheKey] = snapshot
        return snapshot
    }

    /// The identity of a tool reached through one of Xcode's `/usr/bin` shims.
    ///
    /// A shim is a few kilobytes of `xcrun` that forwards to the tool in the
    /// selected developer directory, and its bytes do not change when Xcode
    /// does, so digesting it would let a host build or test survive a
    /// toolchain update. The digest is the forwarded tool's content and, for a
    /// full Xcode, its `version.plist`, which names the build that ships the
    /// compiler, Clang, and the SDKs together. The path in the identity stays
    /// the shim's, so two machines with Xcode in different places agree.
    private func appleDeveloperToolDigest(
        _ path: FilePath,
        environment: [String: String]
    ) throws -> ArtifactDigest? {
        #if os(macOS)
        guard path.removingLastComponent() == FilePath("/usr/bin"),
            let name = path.lastComponent?.string,
            let developer = selectedDeveloperDirectory(environment: environment)
        else { return nil }
        let candidates = [
            developer.appending("Toolchains/XcodeDefault.xctoolchain/usr/bin").appending(name),
            developer.appending("usr/bin").appending(name),
        ]
        guard
            let tool = candidates.first(where: {
                FileManager.default.isExecutableFile(atPath: $0.string)
            })
        else { return nil }
        var encoder = IdentityEncoder()
        encoder.append("apple-developer-tool")
        encoder.append(
            digest: try digests.digest(
                file: FilePath(URL(fileURLWithPath: tool.string).resolvingSymlinksInPath().path)))
        let version = developer.removingLastComponent().appending("version.plist")
        if FileManager.default.fileExists(atPath: version.string) {
            encoder.append(digest: try digests.digest(file: version))
        }
        return .sha256(encoder.bytes)
        #else
        return nil
        #endif
    }

    package func persistDigestIndex() throws {
        try digests.persist()
    }
}

private func resolveExecutable(_ name: String, path: String?) -> FilePath? {
    guard let path else { return nil }
    for directory in path.split(separator: ":", omittingEmptySubsequences: false) {
        let candidate = FilePath(String(directory)).appending(name)
        if FileManager.default.isExecutableFile(atPath: candidate.string) {
            return candidate
        }
    }
    return nil
}

#if os(macOS)
/// The developer directory `xcrun` forwards to: `DEVELOPER_DIR` when set,
/// otherwise the one `xcode-select` recorded.
private func selectedDeveloperDirectory(environment: [String: String]) -> FilePath? {
    if let value = environment["DEVELOPER_DIR"], !value.isEmpty {
        return FilePath(value)
    }
    guard
        let target = try? FileManager.default.destinationOfSymbolicLink(
            atPath: "/var/db/xcode_select_link")
    else { return nil }
    return FilePath(target)
}
#endif
