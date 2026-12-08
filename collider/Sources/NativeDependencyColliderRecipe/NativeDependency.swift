import ColliderCore
import Foundation
import SystemPackage

/// A third-party native library Nucleus consumes prebuilt.
///
/// Its fingerprint is a digest of the declared inputs alone: the submodule
/// commits the index pins, the files that decide the build, and the recipe's
/// build arguments. The runner's installed packages and tool binaries are
/// deliberately not inputs, so a prebuilt stays valid across runner images
/// for every consumer whose declared inputs match. Producer and consumer
/// compute it with this one function, from a checkout that need not contain
/// the submodules.
package struct NativeDependency: Hashable, Sendable {
    package enum Input: Hashable, Sendable {
        /// A submodule, by the commit the superproject's index pins.
        case gitlink(String)
        /// A repository-relative file, by content.
        case file(String)
        /// Every regular file beneath a repository-relative directory, by
        /// relative path and content.
        case directory(String)
        /// A build argument or other recipe-defined value.
        case value(name: String, value: String)
    }

    package let name: String
    package let platform: String
    /// Raised in the change that alters build logic the inputs do not
    /// capture.
    package let revision: Int
    package let inputs: [Input]
    /// Where the recipe builds it, and so where its packaging and install run.
    /// Nil leaves them to any host.
    package let builtOn: ExecutionPlatform?

    package init(
        name: String, platform: String, revision: Int, inputs: [Input],
        builtOn: ExecutionPlatform? = nil
    ) {
        self.name = name
        self.platform = platform
        self.revision = revision
        self.inputs = inputs
        self.builtOn = builtOn
    }

    /// `<name>-<platform>`, unique among native dependencies.
    package var key: String { "\(name)-\(platform)" }

    package func fingerprint(repositoryRoot: FilePath) throws -> ArtifactDigest {
        var bytes: [UInt8] = []
        func append(_ string: String) {
            let utf8 = Array(string.utf8)
            let count = UInt64(utf8.count)
            bytes += (0..<8).reversed().map { UInt8(truncatingIfNeeded: count >> ($0 * 8)) }
            bytes += utf8
        }
        append("native-dependency")
        append(name)
        append(platform)
        append(String(revision))
        let gitlinks = try Self.gitlinks(
            inputs.compactMap { if case .gitlink(let path) = $0 { path } else { nil } },
            repositoryRoot: repositoryRoot)
        for input in inputs {
            switch input {
            case .gitlink(let path):
                append("gitlink")
                append(path)
                append(gitlinks[path]!)
            case .file(let path):
                append("file")
                append(path)
                append(try Self.digest(file: repositoryRoot.appending(path)))
            case .directory(let path):
                append("directory")
                append(path)
                let root = repositoryRoot.appending(path)
                for relative in try Self.regularFiles(beneath: root) {
                    append(relative)
                    append(try Self.digest(file: root.appending(relative)))
                }
            case .value(let name, let value):
                append("value")
                append(name)
                append(value)
            }
        }
        return ArtifactDigest.sha256(bytes)
    }

    private static func digest(file: FilePath) throws -> String {
        guard let data = FileManager.default.contents(atPath: file.string) else {
            throw NativeDependencyFailure.missingInput(file.string)
        }
        return ArtifactDigest.sha256(data).hexadecimal
    }

    private static func regularFiles(beneath root: FilePath) throws -> [String] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: root.string),
                includingPropertiesForKeys: [.isRegularFileKey])
        else { throw NativeDependencyFailure.missingInput(root.string) }
        var files: [String] = []
        let prefix = URL(fileURLWithPath: root.string).standardizedFileURL.path + "/"
        for case let url as URL in enumerator
        where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            files.append(String(url.standardizedFileURL.path.dropFirst(prefix.count)))
        }
        return files.sorted()
    }

    /// The commit each path's gitlink pins in the index, read with one `git
    /// ls-files`. A path that is not a gitlink is an error rather than an
    /// input silently left out.
    static func gitlinks(
        _ paths: [String],
        repositoryRoot: FilePath
    ) throws -> [String: String] {
        guard !paths.isEmpty else { return [:] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments =
            ["git", "-C", repositoryRoot.string, "ls-files", "--stage", "-z", "--"] + paths
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NativeDependencyFailure.gitFailed(paths)
        }
        var links: [String: String] = [:]
        for record in data.split(separator: 0) {
            let line = String(decoding: record, as: UTF8.self)
            let parts = line.split(separator: "\t", maxSplits: 1)
            let fields = parts.first?.split(separator: " ") ?? []
            guard parts.count == 2, fields.count == 3, fields[0] == "160000" else { continue }
            links[String(parts[1])] = String(fields[1])
        }
        for path in paths where links[path] == nil {
            throw NativeDependencyFailure.notAGitlink(path)
        }
        return links
    }
}

package enum NativeDependencyFailure: Error, CustomStringConvertible {
    case missingInput(String)
    case gitFailed([String])
    case notAGitlink(String)
    case notBuilt(key: String, fingerprint: String)

    package var description: String {
        switch self {
        case .missingInput(let path):
            "native dependency input \(path) does not exist"
        case .gitFailed(let paths):
            "git could not list the gitlinks \(paths.joined(separator: ", "))"
        case .notAGitlink(let path):
            "\(path) is not a submodule gitlink in the index"
        case .notBuilt(let key, let fingerprint):
            "native dependency \(key) at fingerprint \(fingerprint) is neither published "
                + "nor built here; `collider build native-deps` builds it from source, "
                + "then `collider bootstrap native-deps` installs it"
        }
    }
}
