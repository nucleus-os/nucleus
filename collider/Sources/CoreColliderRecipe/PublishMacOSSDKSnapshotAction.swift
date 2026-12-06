import ColliderCore
import SystemPackage

struct PublishMacOSSDKSnapshotAction: ColliderAction, ColliderActionIdentity {
    static let kind: ActionKind = "core.publish-macos-sdk-snapshot"
    private static let git = CommandSpec.Executable.path("/usr/bin/git")

    struct Source: Hashable, Sendable {
        let name: String
        let path: FilePath
    }

    let sources: [Source]
    let tracyHeaders: FilePath
    let framework: FilePath
    let output: FilePath
    let manifest: String
    let version: String

    var identity: Self { self }

    func encode(into encoder: inout IdentityEncoder) {
        encoder.appendSequence(sources) { encoder, source in
            encoder.append(source.name)
            encoder.append(path: source.path)
        }
        encoder.append(path: tracyHeaders)
        encoder.append(path: framework)
        encoder.append(path: output)
        encoder.append(manifest)
        encoder.append(version)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [ActionToolRequirement("git", executable: Self.git, role: .semantic)],
            effects: sources.map { ActionEffect(.read, scope: .input($0.path)) } + [
                ActionEffect(.read, scope: .input(tracyHeaders)),
                ActionEffect(.read, scope: .input(framework)),
                ActionEffect(.readWrite, scope: .output(output)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        if try context.files.metadataWithoutFollowingSymlinks(for: output) != nil {
            try context.files.remove(output)
        }
        let work = output.appending("package")
        let repository = output.appending("nucleus-sdk.git")
        let targetRoot = work.appending("Sources")
        try context.files.createDirectory(targetRoot)
        for source in sources {
            try context.files.copyTree(from: source.path, to: targetRoot.appending(source.name))
        }
        try context.files.copyTree(
            from: tracyHeaders, to: targetRoot.appending("TracyBridge/tracy-public"))
        try context.files.copyTree(from: framework, to: work.appending("NucleusSkia.xcframework"))
        try context.files.write(Array(manifest.utf8), to: work.appending("Package.swift"))

        try await git(
            ["init", "--bare", "--initial-branch=main", repository.string], in: output,
            context: context)
        let arguments = ["--git-dir", repository.string, "--work-tree", work.string]
        try await git(arguments + ["add", "--all", "--force"], in: work, context: context)
        try await git(
            arguments + ["commit", "-m", "Nucleus macOS SDK \(version)"], in: work, context: context
        )
        try await git(arguments + ["tag", version], in: work, context: context)
        try context.files.remove(work)
    }

    private func git(_ arguments: [String], in directory: FilePath, context: ActionContext)
        async throws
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
    }
}
