import ColliderCore
import Foundation
import SystemPackage

/// Assembles what one SDK publication uploads: the generated package tree
/// whose manifest downloads Skia from a GitHub Release, the XCFramework zip
/// that release carries, the documentation site, and a record of the Skia
/// release.
///
/// The Skia release is named by the zip's checksum rather than by the SDK
/// version, so every SDK version built from the same Skia shares one asset and
/// the tree depends on nothing but the monorepo revision. The publisher only
/// chooses the version: it commits this tree and tags it.
package struct AssembleMacOSSDKReleaseAction: ColliderAction, ColliderActionIdentity {
    package static let kind: ActionKind = "core.assemble-macos-sdk-release"
    static let repository = "nucleus-os/nucleus-sdk"
    static let assetName = "NucleusSkia.xcframework.zip"
    static let docsArchiveName = "docs.tar.gz"

    let tree: MacOSSDKPackageTree
    let targetDeclarations: [String]
    let zip: FilePath
    let checksum: FilePath
    /// The packed static site whose base path carries the version placeholder.
    let docs: FilePath
    let output: FilePath

    package init(
        tree: MacOSSDKPackageTree, targetDeclarations: [String], zip: FilePath,
        checksum: FilePath, docs: FilePath, output: FilePath
    ) {
        self.tree = tree
        self.targetDeclarations = targetDeclarations
        self.zip = zip
        self.checksum = checksum
        self.docs = docs
        self.output = output
    }

    package var identity: Self { self }

    package func encode(into encoder: inout IdentityEncoder) {
        tree.encode(into: &encoder)
        encoder.appendSequence(targetDeclarations) { $0.append($1) }
        encoder.append(path: zip)
        encoder.append(path: checksum)
        encoder.append(path: docs)
        encoder.append(path: output)
        encoder.append(Self.repository)
        encoder.append(Self.assetName)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: tree.inputs.map { ActionEffect(.read, scope: .input($0)) } + [
                ActionEffect(.read, scope: .input(zip)),
                ActionEffect(.read, scope: .input(checksum)),
                ActionEffect(.read, scope: .input(docs)),
                ActionEffect(.readWrite, scope: .output(output)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    /// The release that carries the Skia asset for a given checksum.
    package static func binaryTag(checksum: String) -> String {
        "nucleus-skia-\(checksum.prefix(16))"
    }

    package static func assetURL(checksum: String) -> String {
        "https://github.com/\(repository)/releases/download/"
            + "\(binaryTag(checksum: checksum))/\(assetName)"
    }

    package func execute(in context: ActionContext) async throws {
        let checksum = String(decoding: try context.files.read(self.checksum), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard checksum.count == 64, checksum.allSatisfy(\.isHexDigit) else {
            throw Failure.malformedChecksum(self.checksum)
        }
        if try context.files.metadataWithoutFollowingSymlinks(for: output) != nil {
            try context.files.remove(output)
        }
        try tree.write(
            manifest: MacOSSDKSourceClosure.releaseManifest(
                targetDeclarations: targetDeclarations,
                url: Self.assetURL(checksum: checksum), checksum: checksum),
            to: output.appending("package"), files: context.files)
        try context.files.copy(from: zip, to: output.appending(Self.assetName))
        try context.files.copy(from: docs, to: output.appending(Self.docsArchiveName))
        let record = Record(
            repository: Self.repository, binaryTag: Self.binaryTag(checksum: checksum),
            asset: Self.assetName, checksum: checksum,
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
        package let repository: String
        package let binaryTag: String
        package let asset: String
        package let checksum: String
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
                "the XCFramework checksum is not a SHA-256 digest: \(path)"
            }
        }
    }
}
