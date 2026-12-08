import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

/// Skia's source root as its Linux and Android builds read it.
///
/// GN needs one root holding the checkout with the DEPS checkouts beneath it,
/// at the paths DEPS names. Skia ignores those paths, so a clean checkout does
/// not have them, and a build must not write the checkout it reads. The view is
/// built in the store instead: links to the checkout's top-level entries and to
/// the dependency roots, and every top-level directory that holds a nested
/// dependency root (`third_party`, `agents`) rebuilt as real directories of
/// per-file links, so Skia's `../externals/...` references resolve beneath the
/// view rather than the checkout. Every link names a path in the checkout or
/// the materialization root.
package struct AssembleSkiaSourceViewAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let skia: FilePath
        let dependencies: FilePath
        let view: FilePath
        let dependencyRoots: [String]

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: skia)
            encoder.append(path: dependencies)
            encoder.append(path: view)
            encoder.appendSequence(dependencyRoots) { $0.append($1) }
        }
    }

    package static let kind: ActionKind = "core.assemble-skia-source-view"

    package let skia: FilePath
    /// The DEPS materialization root.
    package let dependencies: FilePath
    package let view: FilePath
    package let dependencyRoots: [String]

    package init(
        skia: FilePath, dependencies: FilePath, view: FilePath, dependencyRoots: [String]
    ) {
        self.skia = skia
        self.dependencies = dependencies
        self.view = view
        self.dependencyRoots = dependencyRoots
    }

    package var identity: Identity {
        Identity(
            skia: skia, dependencies: dependencies, view: view,
            dependencyRoots: dependencyRoots)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.read, scope: .input(skia)),
                ActionEffect(.readWrite, scope: .output(view)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    package func execute(in context: ActionContext) async throws {
        let files = context.files
        let topLevel = Set(dependencyRoots.filter { !$0.contains("/") })
        let nested = dependencyRoots.filter { $0.contains("/") }
        for root in nested
        where topLevel.contains(where: { root.hasPrefix($0 + "/") }) {
            throw SkiaSourceViewFailure.unsupportedDependencyRoot(root)
        }
        let expanded = Set(nested.map { String($0.prefix { $0 != "/" }) })
        if try files.metadataWithoutFollowingSymlinks(for: view) != nil {
            try files.remove(view)
        }
        try files.createDirectory(view)
        let replaced = topLevel.union(expanded).union([".git"])
        for entry in try files.listDirectory(skia)
        where !replaced.contains(entry.relativePath) {
            try files.replaceSymlink(
                at: view.appending(entry.relativePath),
                target: skia.appending(entry.relativePath).string)
        }
        for directory in expanded.sorted() {
            try files.createDirectory(view.appending(directory))
            guard try files.metadataWithoutFollowingSymlinks(for: skia.appending(directory)) != nil
            else { continue }
            for entry in try files.listRecursively(skia.appending(directory)) {
                let relative = directory + "/" + entry.relativePath
                guard
                    !nested.contains(where: {
                        relative == $0 || relative.hasPrefix($0 + "/")
                    })
                else { continue }
                let destination = view.appending(relative)
                switch entry.metadata.type {
                case .directory:
                    try files.createDirectory(destination)
                default:
                    try files.replaceSymlink(
                        at: destination,
                        target: skia.appending(relative).string)
                }
            }
        }
        for root in topLevel.sorted() + nested {
            let destination = view.appending(root)
            try files.createDirectory(destination.removingLastComponent())
            try files.replaceSymlink(
                at: destination,
                target: dependencies.appending(root).string)
        }
    }
}
