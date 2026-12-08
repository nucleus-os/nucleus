import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

package struct MaterializeSkiaDependenciesAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let skia: FilePath
        let destination: FilePath
        let dependencies: [SkiaGitDependency]

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: skia)
            encoder.append(path: destination)
            encoder.appendSequence(dependencies) { dependencyEncoder, dependency in
                dependencyEncoder.append(dependency.relativePath)
                dependencyEncoder.append(dependency.remote)
                dependencyEncoder.append(dependency.commit)
            }
        }
    }

    package static let kind: ActionKind = "core.materialize-skia-dependencies"

    package let skia: FilePath
    /// Where the checkouts are written.
    ///
    /// Skia's DEPS name paths relative to its source root, and the build finds
    /// them there, but that root is a submodule of a checkout this identity
    /// may read and never own. Materializing into it made every graph run a
    /// write to someone else's working tree, which fails outright once the
    /// executing identity is not the checkout's owner. The paths are mirrored
    /// under a root Collider does own, and the build is given them where it
    /// expects them by a mount rather than by a copy.
    package let destination: FilePath
    package let dependencies: [SkiaGitDependency]
    package let environment: [String: String]

    package init(
        skia: FilePath,
        destination: FilePath,
        dependencies: [SkiaGitDependency],
        environment: [String: String]
    ) {
        self.skia = skia
        self.destination = destination
        self.dependencies = dependencies
        self.environment = environment
    }

    package var identity: Identity {
        Identity(
            skia: skia, destination: destination, dependencies: dependencies)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "git", executable: .named("git"), role: .operational)
            ],
            // What it reads from the checkout, and one place it writes. The
            // per-checkout `.checkout` effects this replaces were the
            // declaration that a verification writes the tree it verifies.
            effects: [
                ActionEffect(.read, scope: .input(skia.appending("DEPS"))),
                ActionEffect(
                    .read,
                    scope: .input(skia.appending("sync-deps.disable"))),
                ActionEffect(.readWrite, scope: .publication(destination)),
            ],
            // Each dependency is fetched at the exact commit DEPS pins.
            networkAccess: .contentAddressed,
            executionPlatform: .host)
    }

    package func execute(in context: ActionContext) async throws {
        let disabled = skia.appending("sync-deps.disable")
        guard try context.files.metadata(for: disabled) == nil else {
            throw SkiaDependencyFailure.disabled(disabled)
        }
        try context.files.createDirectory(destination)
        let concurrencyLimit = 8
        for start in stride(from: 0, to: dependencies.count, by: concurrencyLimit) {
            let end = min(start + concurrencyLimit, dependencies.count)
            let batch = dependencies[start..<end]
            try await withThrowingTaskGroup(of: Void.self) { group in
                for dependency in batch {
                    group.addTask {
                        try await materialize(dependency, context: context)
                    }
                }
                try await group.waitForAll()
            }
        }
    }

    private func materialize(
        _ dependency: SkiaGitDependency,
        context: ActionContext
    ) async throws {
        try context.cancellation.check()
        let checkout = destination.appending(dependency.relativePath)
        if try await checkoutIsExact(dependency, at: checkout, context: context) {
            return
        }

        try context.files.createDirectory(checkout.removingLastComponent())
        let gitDirectory = checkout.appending(".git")
        if try context.files.metadata(for: gitDirectory) == nil {
            try await requireSuccess(
                ["init", checkout.string],
                workingDirectory: destination,
                context: context)
            try await requireSuccess(
                ["-C", checkout.string, "remote", "add", "origin", dependency.remote],
                workingDirectory: destination,
                context: context)
        } else {
            let origin = try await git(
                ["-C", checkout.string, "remote", "get-url", "origin"],
                workingDirectory: destination,
                context: context)
            let operation = origin.succeeded ? "set-url" : "add"
            try await requireSuccess(
                [
                    "-C", checkout.string, "remote", operation, "origin",
                    dependency.remote,
                ],
                workingDirectory: destination,
                context: context)
        }

        let object = try await git(
            ["-C", checkout.string, "cat-file", "-e", "\(dependency.commit)^{commit}"],
            workingDirectory: destination,
            context: context)
        if object.status != 0 {
            try await requireSuccess(
                [
                    "-C", checkout.string, "fetch", "--no-tags", "--depth=1",
                    "origin", dependency.commit,
                ],
                workingDirectory: destination,
                context: context)
        }
        try await requireSuccess(
            ["-C", checkout.string, "checkout", "--detach", "--force", dependency.commit],
            workingDirectory: destination,
            context: context)
        guard try await checkoutIsExact(dependency, at: checkout, context: context)
        else {
            let resolved = try await git(
                ["-C", checkout.string, "rev-parse", "HEAD"],
                workingDirectory: destination,
                context: context)
            throw SkiaDependencyFailure.wrongCommit(
                dependency.relativePath,
                expected: dependency.commit,
                actual: resolved.standardOutput)
        }
    }

    private func checkoutIsExact(
        _ dependency: SkiaGitDependency,
        at checkout: FilePath,
        context: ActionContext
    ) async throws -> Bool {
        guard try context.files.metadata(for: checkout.appending(".git")) != nil else {
            return false
        }
        async let origin = git(
            ["-C", checkout.string, "remote", "get-url", "origin"],
            workingDirectory: destination,
            context: context)
        async let head = git(
            ["-C", checkout.string, "rev-parse", "HEAD"],
            workingDirectory: destination,
            context: context)
        async let expected = git(
            ["-C", checkout.string, "rev-parse", "\(dependency.commit)^{commit}"],
            workingDirectory: destination,
            context: context)
        async let status = git(
            [
                "-C", checkout.string, "status", "--porcelain",
                "--untracked-files=no",
            ],
            workingDirectory: destination,
            context: context)
        let (resolvedOrigin, resolvedHead, resolvedExpected, resolvedStatus) = try await (
            origin, head, expected, status
        )
        guard resolvedStatus.succeeded else {
            throw SkiaDependencyFailure.invalidCheckout(dependency.relativePath)
        }
        guard resolvedStatus.standardOutput.isEmpty else {
            throw SkiaDependencyFailure.trackedModifications(
                dependency.relativePath, status: resolvedStatus.standardOutput)
        }
        return resolvedOrigin.succeeded && resolvedHead.succeeded
            && resolvedExpected.succeeded
            && resolvedOrigin.standardOutput.trimmingCharacters(
                in: .whitespacesAndNewlines) == dependency.remote
            && resolvedHead.standardOutput.trimmingCharacters(
                in: .whitespacesAndNewlines)
                == resolvedExpected.standardOutput.trimmingCharacters(
                    in: .whitespacesAndNewlines)
    }

    private func requireSuccess(
        _ arguments: [String],
        workingDirectory: FilePath,
        context: ActionContext
    ) async throws {
        let result = try await git(
            arguments,
            workingDirectory: workingDirectory,
            context: context)
        guard result.succeeded else {
            throw result.executionFailure(reason: "Skia dependency git command failed")
        }
    }

    private func git(
        _ arguments: [String],
        workingDirectory: FilePath,
        context: ActionContext
    ) async throws -> CommandResult {
        try await context.commands.execute(
            CommandSpec(
                executable: .named("git"),
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment,
                // Only standard output is parsed. Diagnostics a host prints on
                // standard error are not repository state.
                output: .captured(limit: 1_048_576)))
    }
}
