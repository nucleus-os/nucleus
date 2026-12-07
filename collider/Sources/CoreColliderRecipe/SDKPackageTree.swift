import ColliderCore
import SystemPackage

/// The generated SDK package's source tree: every target's sources under
/// `Sources/`, Tracy's public headers beside the bridge that compiles them, the
/// package files (`sdk-package/`: the README and the agent skill with its
/// plugin manifests) at the root, and the manifest. Snapshots and releases
/// write the same tree and differ only in how the manifest names the Skia
/// binary targets. The monorepo's `Package.resolved` sets the version each
/// package dependency is required from.
package struct SDKPackageTree: Hashable, Sendable {
    package struct Source: Hashable, Sendable {
        let name: String
        let path: FilePath

        package init(name: String, path: FilePath) {
            self.name = name
            self.path = path
        }
    }

    let sources: [Source]
    let tracyHeaders: FilePath
    let packageFiles: FilePath
    let resolved: FilePath
    /// The identities of the packages whose products the SDK depends on.
    let packages: [String]

    package init(
        sources: [Source], tracyHeaders: FilePath, packageFiles: FilePath,
        resolved: FilePath, packages: [String]
    ) {
        self.sources = sources
        self.tracyHeaders = tracyHeaders
        self.packageFiles = packageFiles
        self.resolved = resolved
        self.packages = packages
    }

    var inputs: [FilePath] { sources.map(\.path) + [tracyHeaders, packageFiles, resolved] }

    /// What a task that writes the tree reads.
    var artifactInputs: [ArtifactInput] {
        (sources.map(\.path) + [tracyHeaders, packageFiles]).map { .sourceCheckout($0) }
            + [.file(resolved)]
    }

    /// The package dependencies the manifest declares.
    func packageDependencies(files: ActionFileSystem) throws -> [SDKPackageDependency] {
        try SDKPackageDependency.resolved(try files.read(resolved), identities: packages)
    }

    func encode(into encoder: inout IdentityEncoder) {
        encoder.appendSequence(sources) { encoder, source in
            encoder.append(source.name)
            encoder.append(path: source.path)
        }
        encoder.append(path: tracyHeaders)
        encoder.append(path: packageFiles)
        encoder.append(path: resolved)
        encoder.appendSequence(packages) { $0.append($1) }
    }

    func write(manifest: String, to root: FilePath, files: ActionFileSystem) throws {
        let targetRoot = root.appending("Sources")
        try files.createDirectory(targetRoot)
        for source in sources {
            try files.copyTree(from: source.path, to: targetRoot.appending(source.name))
        }
        try files.copyTree(
            from: tracyHeaders, to: targetRoot.appending("TracyBridge/tracy-public"))
        for entry in try files.listDirectory(packageFiles) {
            let destination = root.appending(entry.relativePath)
            if entry.metadata.type == .directory {
                try files.copyTree(from: entry.path, to: destination)
            } else {
                try files.copy(from: entry.path, to: destination)
            }
        }
        try files.write(Array(manifest.utf8), to: root.appending("Package.swift"))
    }
}
