import ColliderCore
import SystemPackage

/// Commits the generated SDK package, with the Skia XCFramework and the Linux
/// Skia artifact bundle beside it, to a bare repository a SwiftPM mirror can
/// point the SDK's URL at.
///
/// The snapshot's version is `0.9999.<n>`, where `n` comes from the commit's
/// tree. Its minor is above every version the publisher assigns, so a game's
/// `from:` requirement written against any published version accepts it, and
/// its patch differs whenever its contents do, so SwiftPM never sees one
/// version with two contents. `swift package update` picks up a new export.
package struct PublishSDKSnapshotAction: ColliderAction, ColliderActionIdentity {
    package static let kind: ActionKind = "core.publish-sdk-snapshot"
    private static let git = CommandSpec.Executable.path("/usr/bin/git")

    let tree: SDKPackageTree
    let targetDeclarations: [String]
    let framework: FilePath
    let linuxBundle: FilePath
    let output: FilePath

    package static let localMinor = 9999

    /// The version a snapshot whose commit has `tree` as its tree carries.
    package static func version(tree: String) -> String {
        "0.\(localMinor).\(UInt32(tree.prefix(8), radix: 16) ?? 0)"
    }

    package var identity: Self { self }

    package func encode(into encoder: inout IdentityEncoder) {
        tree.encode(into: &encoder)
        encoder.appendSequence(targetDeclarations) { $0.append($1) }
        encoder.append(path: framework)
        encoder.append(path: linuxBundle)
        encoder.append(path: output)
        encoder.append("0.\(Self.localMinor)")
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            tools: [ActionToolRequirement("git", executable: Self.git, role: .semantic)],
            effects: tree.inputs.map { ActionEffect(.read, scope: .input($0)) } + [
                ActionEffect(.read, scope: .input(framework)),
                ActionEffect(.read, scope: .input(linuxBundle)),
                ActionEffect(.readWrite, scope: .output(output)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    package func execute(in context: ActionContext) async throws {
        if try context.files.metadataWithoutFollowingSymlinks(for: output) != nil {
            try context.files.remove(output)
        }
        let work = output.appending("package")
        let repository = output.appending("nucleus-sdk.git")
        let manifest = SDKSourceClosure.snapshotManifest(
            targetDeclarations: targetDeclarations,
            packages: try tree.packageDependencies(files: context.files))
        try tree.write(manifest: manifest, to: work, files: context.files)
        try context.files.copyTree(from: framework, to: work.appending("NucleusSkia.xcframework"))
        try context.files.copyTree(
            from: linuxBundle, to: work.appending(LinuxSkiaSDKBundle.directoryName))

        try await git(
            ["init", "--quiet", "--bare", "--initial-branch=main", repository.string],
            in: output,
            context: context)
        let arguments = ["--git-dir", repository.string, "--work-tree", work.string]
        try await git(arguments + ["add", "--all", "--force"], in: work, context: context)
        let tree = try await git(arguments + ["write-tree"], in: work, context: context)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let version = Self.version(tree: tree)
        // Quiet: the summary names every file, which outgrows the captured
        // output for a whole SDK.
        try await git(
            arguments + ["commit", "--quiet", "-m", "Nucleus SDK \(version)"], in: work,
            context: context)
        try await git(
            arguments + ["tag", "-m", "Nucleus SDK \(version)", version],
            in: work, context: context)
        try context.files.remove(work)
        try context.files.write(Array("\(version)\n".utf8), to: output.appending("version"))
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: FilePath, context: ActionContext)
        async throws -> String
    {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: Self.git, arguments: arguments, workingDirectory: directory,
                environment: [
                    "GIT_AUTHOR_NAME": "Nucleus SDK", "GIT_AUTHOR_EMAIL": "sdk@nucleus-os.org",
                    "GIT_COMMITTER_NAME": "Nucleus SDK",
                    "GIT_COMMITTER_EMAIL": "sdk@nucleus-os.org",
                    "GIT_AUTHOR_DATE": "2000-01-01T00:00:00Z",
                    "GIT_COMMITTER_DATE": "2000-01-01T00:00:00Z",
                    "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                ], output: .combined(limit: 65_536)))
        guard result.succeeded else {
            throw result.executionFailure(reason: "SDK repository snapshot failed")
        }
        return result.standardOutput
    }
}
