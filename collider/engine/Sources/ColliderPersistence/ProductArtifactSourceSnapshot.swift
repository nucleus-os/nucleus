import ColliderCore
import ColliderProcess
import Foundation
import SystemPackage

public struct ProductArtifactSourceSnapshot: Codable, Equatable, Sendable {
    public let closure: ArtifactDigest
    public let submoduleClosures: [ProductArtifactSourceClosure]
    public let provenance: ProductArtifactProvenance

    public init(
        closure: ArtifactDigest,
        submoduleClosures: [ProductArtifactSourceClosure],
        provenance: ProductArtifactProvenance
    ) {
        self.closure = closure
        self.submoduleClosures = submoduleClosures
        self.provenance = provenance
    }

    public static func capture(
        repositoryRoot: FilePath,
        sourceAuthority: ProductArtifactSourceAuthority,
        assertedCommit: String? = nil,
        assertedBranch: String? = nil,
        sourcePaths: [FilePath]? = nil,
        observe: SourceCaptureObserver? = nil
    ) async throws -> Self {
        let sourcePaths = sourcePaths ?? [repositoryRoot]
        guard !sourcePaths.isEmpty else {
            throw ProductArtifactStoreFailure("product source closure is empty")
        }
        let scopes = try sourcePaths.map { path -> String in
            guard let relative = path.relativeSubpath(from: repositoryRoot) else {
                throw ProductArtifactStoreFailure(
                    "product source path is outside the repository: \(path)")
            }
            return relative.string
        }
        // Digesting the closure descends into every submodule under it, so the
        // per-submodule digests below are the values that walk already
        // produced. Recomputing them read the whole submodule graph a second
        // time -- the swift checkout's 31,220 paths twice per capture -- for
        // numbers the first read had in hand.
        let closure = try await SourceClosureIdentity.capture(
            sourcePaths,
            observe: observe)
        let submodulePaths = try await submodulePaths(repositoryRoot).filter {
            relative in
            scopes.contains {
                sourcePath(relative, isWithin: $0)
                    || sourcePath($0, isWithin: relative)
            }
        }
        var submodules: [ProductArtifactSourceClosure] = []
        for relative in submodulePaths {
            // The walk keys nested checkouts by the path Git reported for
            // the repository, so the lookup has to canonicalize the same way
            // or it misses and reads the submodule again.
            let path = canonicalFileSystemPath(repositoryRoot.appending(relative))
            // A submodule the walk did not reach is one the closure does not
            // contain, so its digest is not a value this capture already has.
            let digest: ArtifactDigest
            if let walked = closure.nested[path] {
                digest = walked
            } else {
                digest = try await SourceClosureIdentity.digest(
                    [path], observe: observe)
            }
            submodules.append(
                ProductArtifactSourceClosure(relativePath: relative, digest: digest))
        }
        let head = try await gitText(
            at: repositoryRoot,
            arguments: ["rev-parse", "HEAD"])
        if sourceAuthority == .protectedMain {
            guard let assertedCommit, isFullGitCommit(assertedCommit) else {
                throw ProductArtifactStoreFailure(
                    "protected-main source requires an exact 40-character commit")
            }
            guard assertedBranch == "refs/heads/main" else {
                throw ProductArtifactStoreFailure(
                    "protected-main source requires refs/heads/main")
            }
        }
        let checkoutBranch = try await gitText(
            at: repositoryRoot,
            arguments: ["symbolic-ref", "-q", "HEAD"],
            permitsNoMatch: true)
        if let assertedCommit, assertedCommit != head {
            throw ProductArtifactStoreFailure(
                "asserted source commit does not match the checked-out HEAD")
        }
        if let assertedBranch, assertedBranch != checkoutBranch,
            sourceAuthority != .protectedMain
        {
            throw ProductArtifactStoreFailure(
                "asserted source branch does not match the checked-out branch")
        }
        let provenanceScopes =
            sourceAuthority == .protectedMain ? [""] : scopes
        let changed = try await gitPaths(
            at: repositoryRoot,
            arguments: ["diff", "--name-only", "-z", "HEAD", "--"]
        ).filter { path in
            provenanceScopes.contains { sourcePath(path, isWithin: $0) }
        }
        let untracked = try await gitPaths(
            at: repositoryRoot,
            arguments: ["ls-files", "--others", "--exclude-standard", "-z"]
        ).filter { path in
            provenanceScopes.contains { sourcePath(path, isWithin: $0) }
        }
        return try Self(
            closure: closure.digest,
            submoduleClosures: submodules,
            provenance: ProductArtifactProvenance(
                baseCommit: assertedCommit ?? head,
                branch: assertedBranch ?? checkoutBranch,
                dirtyPaths: Array(Set(changed).union(untracked)).sorted(),
                sourceAuthority: sourceAuthority))
    }
}

private func isFullGitCommit(_ value: String) -> Bool {
    value.count == 40
        && value.utf8.allSatisfy { byte in
            switch byte {
            case 48...57, 97...102: true
            default: false
            }
        }
}

private func sourcePath(_ candidate: String, isWithin scope: String) -> Bool {
    scope.isEmpty || candidate == scope || candidate.hasPrefix(scope + "/")
}

private func submodulePaths(_ repositoryRoot: FilePath) async throws -> [String] {
    guard repositoryRoot.appending(".gitmodules").exists() else { return [] }
    let output =
        try await gitText(
            at: repositoryRoot,
            arguments: [
                "config", "--file", ".gitmodules", "--get-regexp", "path",
            ],
            permitsNoMatch: true) ?? ""
    return try output.split(separator: "\n").map { line in
        guard let separator = line.firstIndex(of: " ") else {
            throw ProductArtifactStoreFailure(
                "Git returned malformed submodule configuration")
        }
        return String(line[line.index(after: separator)...])
    }.sorted()
}

private func gitPaths(
    at repositoryRoot: FilePath,
    arguments: [String]
) async throws -> [String] {
    try await runGit(at: repositoryRoot, arguments: arguments).output
        .split(separator: 0)
        .map { record in
            guard let path = String(data: Data(record), encoding: .utf8) else {
                throw ProductArtifactStoreFailure(
                    "Git returned a non-UTF-8 source path")
            }
            return path
        }
}

private func gitText(
    at repositoryRoot: FilePath,
    arguments: [String],
    permitsNoMatch: Bool = false
) async throws -> String? {
    let result = try await runGit(
        at: repositoryRoot,
        arguments: arguments,
        permitsNoMatch: permitsNoMatch)
    guard result.status == 0 else { return nil }
    return String(decoding: result.output, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private struct SourceGitResult {
    let status: Int32
    let output: [UInt8]
}

private func runGit(
    at repositoryRoot: FilePath,
    arguments: [String],
    permitsNoMatch: Bool = false
) async throws -> SourceGitResult {
    var environment = ProcessInfo.processInfo.environment
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["LC_ALL"] = "C"
    let capture: CapturedChildProcess.Capture
    do {
        capture = try await CapturedChildProcess.capture(
            executable: FilePath("/usr/bin/git"),
            arguments: ["--no-optional-locks"] + arguments,
            workingDirectory: repositoryRoot,
            environment: environment)
    } catch {
        throw ProductArtifactStoreFailure(
            "could not execute Git for source provenance: \(error)")
    }
    if capture.status != 0 && !(permitsNoMatch && capture.status == 1) {
        throw ProductArtifactStoreFailure(
            "Git failed while reading source provenance: \(capture.standardErrorText)")
    }
    return SourceGitResult(status: capture.status, output: capture.standardOutput)
}

extension FilePath {
    fileprivate func exists() -> Bool {
        (try? stat(followTargetSymlink: false)) != nil
    }
}
