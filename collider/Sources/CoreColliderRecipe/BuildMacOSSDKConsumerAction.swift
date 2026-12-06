import ColliderCore
import Foundation
import SystemPackage

struct BuildMacOSSDKConsumerAction: ColliderAction, ColliderActionIdentity {
    static let kind: ActionKind = "core.build-macos-sdk-consumer"
    private static let swift = CommandSpec.Executable.path("/usr/bin/swift")
    private static let sdkURL = "https://github.com/nucleus-os/nucleus-sdk"
    /// SwiftPM clones the mirrored SDK repository by running `git` from the
    /// search path, so a child given no `PATH` fails every clone with an empty
    /// message. The system directories hold the Xcode `git` shim and nothing
    /// the account installed.
    private static let environment = ["PATH": "/usr/bin:/bin"]

    let fixture: FilePath
    let snapshot: FilePath
    let workspace: FilePath

    var identity: Self { self }

    func encode(into encoder: inout IdentityEncoder) {
        encoder.append(path: fixture)
        encoder.append(path: snapshot)
        encoder.append(path: workspace)
        encoder.append(Self.sdkURL)
        for (name, value) in Self.environment.sorted(by: { $0.key < $1.key }) {
            encoder.append(name)
            encoder.append(value)
        }
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [ActionToolRequirement("swift", executable: Self.swift, role: .semantic)],
            effects: [
                ActionEffect(.read, scope: .input(fixture)),
                ActionEffect(.read, scope: .input(snapshot)),
                ActionEffect(.readWrite, scope: .output(workspace)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        if try context.files.metadataWithoutFollowingSymlinks(for: workspace) != nil {
            try context.files.remove(workspace)
        }
        try context.files.createDirectory(workspace)
        for source in ["Package.swift", "Sources"] {
            let input = fixture.appending(source)
            let output = workspace.appending(source)
            if source == "Sources" {
                try context.files.copyTree(from: input, to: output)
            } else {
                try context.files.copy(from: input, to: output)
            }
        }

        let mirror = URL(fileURLWithPath: snapshot.appending("nucleus-sdk.git").string)
        try await swift(
            [
                "package", "config", "set-mirror", "--original", Self.sdkURL, "--mirror",
                mirror.absoluteString,
            ],
            context: context)
        // A fresh machine has never seen an SDK version. Every export tags its
        // snapshot with the same version, so the account's own fingerprint
        // store and repository cache would reject or reuse the previous one.
        let state = workspace.appending(".swiftpm-state")
        let isolation = [
            "--security-path", state.appending("security").string,
            "--cache-path", state.appending("cache").string,
        ]
        try await swift(["build", "--disable-dependency-cache"] + isolation, context: context)
        // The engine client loads the shader library SwiftPM compiled from the
        // SDK's Metal sources in this build, which only running it shows.
        try await swift(["run", "--skip-build"] + isolation + ["EngineConsumer"], context: context)
    }

    private func swift(_ arguments: [String], context: ActionContext) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: Self.swift, arguments: arguments, workingDirectory: workspace,
                environment: Self.environment, output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Standalone macOS SDK consumer build failed")
        }
    }
}
