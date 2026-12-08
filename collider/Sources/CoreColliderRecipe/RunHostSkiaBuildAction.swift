import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

/// Builds Skia with GN and ninja on the macOS host.
///
/// GN reads Skia's source root, and that root is a submodule this identity may
/// read and never write, while its DEPS checkouts are materialized under a root
/// Collider owns. The sandbox reconcile the two with mounts; on the host the
/// build reads an overlay instead: the checkout's top-level entries linked in
/// place, the materialized `buildtools`, and `third_party` rebuilt as real
/// directories of per-file links. The directories have to be real, because
/// Skia's third-party build files reach their sources as `../externals/...`
/// and a linked directory would resolve that against the checkout, where
/// nothing is materialized.
struct RunHostSkiaBuildAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let skia: FilePath
        let materializationRoot: FilePath
        let buildDirectory: FilePath
        let exportDirectory: FilePath
        let gnArguments: [String]
        let archives: [String]

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: skia)
            encoder.append(path: materializationRoot)
            encoder.append(path: buildDirectory)
            encoder.append(path: exportDirectory)
            encoder.appendSequence(gnArguments) { $0.append($1) }
            encoder.appendSequence(archives) { $0.append($1) }
        }
    }

    static let kind: ActionKind = "core.build-skia-host"

    let skia: FilePath
    let materializationRoot: FilePath
    let buildDirectory: FilePath
    let exportDirectory: FilePath
    let gn: ExecutableReference
    let ninja: ExecutableReference
    /// Wraps every compile. Its cache never decides whether the build is
    /// current, so neither it nor its directory is part of the identity.
    let ccache: ExecutableReference
    let compilerCache: FilePath
    let gnArguments: [String]
    let archives: [String]
    let environment: [String: String]

    var identity: Identity {
        Identity(
            skia: skia,
            materializationRoot: materializationRoot,
            buildDirectory: buildDirectory,
            exportDirectory: exportDirectory,
            gnArguments: gnArguments,
            archives: archives)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement("gn", executable: gn.executable, role: .semantic),
                ActionToolRequirement("clang", executable: .named("clang"), role: .semantic),
                ActionToolRequirement(
                    "clang++", executable: .named("clang++"), role: .semantic),
                ActionToolRequirement("ninja", executable: ninja.executable, role: .operational),
                ActionToolRequirement(
                    "ccache", executable: ccache.executable, role: .operational),
                ActionToolRequirement(
                    "python3", executable: .operationalNamed("python3"),
                    role: .operational),
            ],
            effects: [
                ActionEffect(.read, scope: .input(skia)),
                ActionEffect(.read, scope: .input(materializationRoot)),
                ActionEffect(.readWrite, scope: .scratch(buildDirectory)),
                ActionEffect(.readWrite, scope: .scratch(compilerCache)),
                ActionEffect(.readWrite, scope: .output(exportDirectory)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        // Ninja decides staleness by timestamp, and the overlay gives every
        // tree the same paths, so objects compiled from one tree look current
        // to another whose files are older: a different checkout of the same
        // revision, or a dependency materialization made before the last
        // build. Each checkout therefore builds in its own slot, and a slot is
        // rebuilt from empty when the dependency tree behind it changes.
        let roots = "skia=\(skia.string)\nexternals=\(materializationRoot.string)\n"
        let key = ArtifactDigest.sha256(Array(skia.string.utf8)).description
            .replacingOccurrences(of: "sha256:", with: "").prefix(16)
        let checkouts = buildDirectory.appending("checkouts")
        let slot = checkouts.appending(String(key))
        try context.files.createDirectory(buildDirectory)
        for entry in try context.files.listDirectory(buildDirectory)
        where entry.relativePath != "checkouts" {
            try context.files.remove(entry.path)
        }
        let stamp = slot.appending("roots")
        if try context.files.metadata(for: stamp) == nil
            || (try context.files.read(stamp)) != Array(roots.utf8)
        {
            try context.files.remove(slot)
        }
        try context.files.createDirectory(slot)
        try context.files.write(Array(roots.utf8), to: stamp)
        let source = slot.appending("source")
        let output = slot.appending("out")
        try buildOverlay(at: source, files: context.files)
        try context.files.createDirectory(output)
        try await run(
            gn.executable,
            [
                "gen", output.string, "--root=" + source.string,
                "--args="
                    + (gnArguments + [#"cc_wrapper="\#(ccache.path.string)""#])
                    .joined(separator: " "),
            ],
            context: context)
        try await run(
            ninja.executable, ["-C", output.string] + ninjaTargets,
            context: context)
        if try context.files.metadataWithoutFollowingSymlinks(for: exportDirectory) != nil {
            try context.files.remove(exportDirectory)
        }
        try context.files.createDirectory(exportDirectory)
        for archive in archives {
            try context.files.copy(
                from: output.appending(archive),
                to: exportDirectory.appending(archive))
        }
    }

    private func buildOverlay(at source: FilePath, files: ActionFileSystem) throws {
        if try files.metadataWithoutFollowingSymlinks(for: source) != nil {
            try files.remove(source)
        }
        try files.createDirectory(source)
        let replaced: Set<String> = [".git", "buildtools", "third_party"]
        for entry in try files.listDirectory(skia)
        where !replaced.contains(entry.relativePath) {
            try files.replaceSymlink(
                at: source.appending(entry.relativePath), target: entry.path.string)
        }
        try files.replaceSymlink(
            at: source.appending("buildtools"),
            target: materializationRoot.appending("buildtools").string)
        let thirdParty = skia.appending("third_party")
        let overlay = source.appending("third_party")
        try files.createDirectory(overlay)
        for entry in try files.listRecursively(thirdParty) {
            let relative = entry.relativePath
            guard relative != "externals", !relative.hasPrefix("externals/") else {
                continue
            }
            let destination = overlay.appending(relative)
            switch entry.metadata.type {
            case .directory:
                try files.createDirectory(destination)
            default:
                try files.replaceSymlink(at: destination, target: entry.path.string)
            }
        }
        try files.replaceSymlink(
            at: overlay.appending("externals"),
            target: materializationRoot.appending("third_party/externals").string)
    }

    /// ccache keys on paths below the build directory relative to it, so a
    /// build in another slot or checkout reuses the same entries, and on the
    /// compiler's own output, since `clang` is the shim Xcode selection moves.
    private var compilerEnvironment: [String: String] {
        environment.merging(
            [
                "CCACHE_DIR": compilerCache.string,
                "CCACHE_BASEDIR": buildDirectory.string,
                "CCACHE_COMPILERCHECK": "%compiler% --version",
                "CCACHE_MAXSIZE": "5G",
                "CCACHE_SLOPPINESS": "include_file_ctime,include_file_mtime,locale,time_macros",
            ],
            uniquingKeysWith: { _, new in new })
    }

    private func run(
        _ executable: CommandSpec.Executable,
        _ arguments: [String],
        context: ActionContext
    ) async throws {
        try context.cancellation.check()
        let result = try await context.commands.execute(
            CommandSpec(
                executable: executable,
                arguments: arguments,
                workingDirectory: buildDirectory,
                environment: compilerEnvironment,
                output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Skia host build failed")
        }
    }
}
