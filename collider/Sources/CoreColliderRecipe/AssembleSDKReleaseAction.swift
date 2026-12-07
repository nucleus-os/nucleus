import ColliderCore
import Foundation
import SystemPackage

/// Assembles what one SDK publication uploads: the generated package tree
/// whose manifest downloads Skia from a GitHub Release, the Skia archives that
/// release carries (the macOS XCFramework and the Linux artifact bundle), the
/// documentation site, and a record of the Skia release.
///
/// The Skia release is named by the archives' checksums rather than by the SDK
/// version, so every SDK version built from the same Skia shares one release
/// and the tree depends on nothing but the monorepo revision. The publisher
/// only chooses the version: it commits this tree and tags it.
package struct AssembleSDKReleaseAction: ColliderAction, ColliderActionIdentity {
    /// One binary target's zipped archive and the file holding its SHA-256.
    package struct Binary: Hashable, Sendable {
        let name: String
        let zip: FilePath
        let checksum: FilePath

        package init(name: String, zip: FilePath, checksum: FilePath) {
            self.name = name
            self.zip = zip
            self.checksum = checksum
        }

        var assetName: String { zip.lastComponent!.string }
    }

    package static let kind: ActionKind = "core.assemble-sdk-release"
    static let repository = "nucleus-os/nucleus-sdk"
    static let docsArchiveName = "docs.tar.gz"

    let tree: SDKPackageTree
    let targetDeclarations: [String]
    let binaries: [Binary]
    /// The packed static site whose base path carries the version placeholder.
    let docs: FilePath
    let output: FilePath

    package init(
        tree: SDKPackageTree, targetDeclarations: [String], binaries: [Binary],
        docs: FilePath, output: FilePath
    ) {
        self.tree = tree
        self.targetDeclarations = targetDeclarations
        self.binaries = binaries
        self.docs = docs
        self.output = output
    }

    package var identity: Self { self }

    package func encode(into encoder: inout IdentityEncoder) {
        tree.encode(into: &encoder)
        encoder.appendSequence(targetDeclarations) { $0.append($1) }
        encoder.appendSequence(binaries) { encoder, binary in
            encoder.append(binary.name)
            encoder.append(path: binary.zip)
            encoder.append(path: binary.checksum)
        }
        encoder.append(path: docs)
        encoder.append(path: output)
        encoder.append(Self.repository)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: tree.inputs.map { ActionEffect(.read, scope: .input($0)) }
                + binaries.flatMap {
                    [
                        ActionEffect(.read, scope: .input($0.zip)),
                        ActionEffect(.read, scope: .input($0.checksum)),
                    ]
                } + [
                    ActionEffect(.read, scope: .input(docs)),
                    ActionEffect(.readWrite, scope: .output(output)),
                ],
            executionPlatform: .macOSARM64Native)
    }

    /// The release that carries the Skia assets with these checksums.
    package static func binaryTag(checksums: [String]) -> String {
        let digest = ArtifactDigest.sha256(Array(checksums.joined(separator: "\n").utf8))
        return "nucleus-skia-\(digest.hexadecimal.prefix(16))"
    }

    package static func assetURL(tag: String, asset: String) -> String {
        "https://github.com/\(repository)/releases/download/\(tag)/\(asset)"
    }

    package func execute(in context: ActionContext) async throws {
        let checksums = try binaries.map { binary in
            let checksum = String(
                decoding: try context.files.read(binary.checksum), as: UTF8.self
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard checksum.count == 64, checksum.allSatisfy(\.isHexDigit) else {
                throw Failure.malformedChecksum(binary.checksum)
            }
            return checksum
        }
        let tag = Self.binaryTag(checksums: checksums)
        if try context.files.metadataWithoutFollowingSymlinks(for: output) != nil {
            try context.files.remove(output)
        }
        try tree.write(
            manifest: SDKSourceClosure.releaseManifest(
                targetDeclarations: targetDeclarations,
                packages: try tree.packageDependencies(files: context.files),
                binaries: zip(binaries, checksums).map {
                    (
                        name: $0.name, url: Self.assetURL(tag: tag, asset: $0.assetName),
                        checksum: $1
                    )
                }),
            to: output.appending("package"), files: context.files)
        for binary in binaries {
            try context.files.copy(from: binary.zip, to: output.appending(binary.assetName))
        }
        try context.files.copy(from: docs, to: output.appending(Self.docsArchiveName))
        let record = Record(
            repository: Self.repository, binaryTag: tag,
            assets: zip(binaries, checksums).map {
                Record.Asset(name: $0.assetName, checksum: $1)
            },
            docsVersionPlaceholder: BuildMacOSSDKDocsAction.versionPlaceholder,
            packageEntries: try context.files.listDirectory(output.appending("package"))
                .map(\.relativePath).sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try context.files.write(
            Array(try encoder.encode(record)) + Array("\n".utf8),
            to: output.appending("release.json"))
    }

    package struct Record: Codable, Equatable {
        package struct Asset: Codable, Equatable {
            package let name: String
            package let checksum: String

            package init(name: String, checksum: String) {
                self.name = name
                self.checksum = checksum
            }
        }

        package let repository: String
        package let binaryTag: String
        package let assets: [Asset]
        /// The text standing for the version in the site's HTML pages.
        package let docsVersionPlaceholder: String
        /// Every entry at the package root, hidden ones included, so the
        /// publisher can refuse a bundle that lost one on the way to it.
        package let packageEntries: [String]
    }

    enum Failure: Error, CustomStringConvertible {
        case malformedChecksum(FilePath)

        var description: String {
            switch self {
            case .malformedChecksum(let path):
                "the Skia archive checksum is not a SHA-256 digest: \(path)"
            }
        }
    }
}
