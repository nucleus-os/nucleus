import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct InstallReactNativeJavaScriptDependenciesAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let root: FilePath
        let cache: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: root)
            encoder.append(path: cache)
            encoder.append("linux")
            encoder.append("multiarch")
            encoder.append("copyfile")
        }
    }

    static let kind: ActionKind = "rn.install-javascript-dependencies"

    let root: FilePath
    let workspace: FilePath
    let cache: FilePath
    let environment: [String: String]

    var identity: Identity { Identity(root: root, cache: cache) }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "bun", executable: .named("bun"), role: .semantic)
            ],
            effects: [
                ActionEffect(.read, scope: .checkout(root)),
                ActionEffect(.readWrite, scope: .scratch(workspace)),
                ActionEffect(.readWrite, scope: .scratch(cache)),
            ],
            lane: .hostExclusive,
            networkAccess: .unrestricted,
            executionPlatform: .macOSARM64Native)
    }

    /// The manifests bun reads to resolve `bun.lock`. Staging exactly these
    /// materializes the workspace without copying the sources it describes.
    private func stagedManifests(
        in context: ActionContext
    ) throws -> [(source: FilePath, relative: String)] {
        var staged: [(FilePath, String)] = [
            (root.appending("package.json"), "package.json"),
            (root.appending("bun.lock"), "bun.lock"),
        ]
        for member in try workspaceMembers(in: context) {
            staged.append(
                (root.appending(member).appending("package.json"), "\(member)/package.json"))
        }
        let patches = root.appending("patches")
        if (try? context.files.listRecursively(patches)) != nil {
            for entry in try context.files.listRecursively(patches)
            where entry.metadata.type == .regular {
                staged.append((entry.path, "patches/\(entry.relativePath)"))
            }
        }
        return staged.map { (source: $0.0, relative: $0.1) }
    }

    private func workspaceMembers(in context: ActionContext) throws -> [String] {
        try reactNativeWorkspaceMembers(root: root, in: context)
    }

    func execute(in context: ActionContext) async throws {
        // bun installs into its working directory, and the working directory
        // may not be the checkout: a build that writes `node_modules` into a
        // checkout leaves that checkout permanently dirty, so source identity
        // would carry an exception for a directory the build itself created.
        // The workspace it needs is exactly a set of manifests, materialized
        // here the way every other build input is. The workspace persists
        // between runs, so a member or patch the checkout no longer has is
        // removed first: bun would otherwise resolve it as part of the
        // workspace and find the lockfile out of date.
        let staged = (try? context.files.listDirectory(workspace)) ?? []
        if staged.contains(where: { $0.path.lastComponent?.string == "package.json" }) {
            let current = Set(try workspaceMembers(in: context))
            for stale in try reactNativeWorkspaceMembers(root: workspace, in: context)
            where !current.contains(stale) {
                try context.files.remove(workspace.appending(stale))
            }
        }
        if (try? context.files.listDirectory(workspace.appending("patches"))) != nil {
            try context.files.remove(workspace.appending("patches"))
        }
        for staged in try stagedManifests(in: context) {
            try context.files.copy(
                from: staged.source,
                to: workspace.appending(staged.relative))
        }
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .named("bun"),
                arguments: [
                    "install",
                    "--frozen-lockfile",
                    "--no-save",
                    "--os", "linux",
                    "--cpu", "*",
                    "--backend", "copyfile",
                    "--cache-dir", cache.string,
                ],
                workingDirectory: workspace,
                environment: environment))
        guard result.succeeded else {
            throw result.executionFailure(
                reason: "JavaScript dependency installation failed")
        }
    }
}
