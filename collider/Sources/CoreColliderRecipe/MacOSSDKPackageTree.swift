import ColliderCore
import SystemPackage

/// The generated SDK package's source tree: every target's sources under
/// `Sources/`, Tracy's public headers beside the bridge that compiles them, and
/// the manifest. Snapshots and releases write the same tree and differ only in
/// how the manifest names the Skia binary target.
package struct MacOSSDKPackageTree: Hashable, Sendable {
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

    package init(sources: [Source], tracyHeaders: FilePath) {
        self.sources = sources
        self.tracyHeaders = tracyHeaders
    }

    var inputs: [FilePath] { sources.map(\.path) + [tracyHeaders] }

    func encode(into encoder: inout IdentityEncoder) {
        encoder.appendSequence(sources) { encoder, source in
            encoder.append(source.name)
            encoder.append(path: source.path)
        }
        encoder.append(path: tracyHeaders)
    }

    func write(manifest: String, to root: FilePath, files: ActionFileSystem) throws {
        let targetRoot = root.appending("Sources")
        try files.createDirectory(targetRoot)
        for source in sources {
            try files.copyTree(from: source.path, to: targetRoot.appending(source.name))
        }
        try files.copyTree(
            from: tracyHeaders, to: targetRoot.appending("TracyBridge/tracy-public"))
        try files.write(Array(manifest.utf8), to: root.appending("Package.swift"))
    }
}
