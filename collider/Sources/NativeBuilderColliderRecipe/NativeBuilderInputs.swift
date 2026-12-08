import ColliderCore
import Foundation
import SystemPackage

struct SwiftPMOverlayInputManifest: Decodable, Hashable, Sendable {
    let swiftPackageManagerRevision: String
    let swiftBuildRevision: String
    let sourceDateEpoch: UInt64

    static func load(from path: FilePath) throws -> Self {
        let data = try Data(contentsOf: URL(filePath: path.string))
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        guard isGitRevision(manifest.swiftPackageManagerRevision),
            isGitRevision(manifest.swiftBuildRevision),
            manifest.sourceDateEpoch > 0
        else {
            throw NativeBuilderInputFailure.invalidManifest
        }
        return manifest
    }

    private static func isGitRevision(_ value: String) -> Bool {
        value.count == 40 && value.allSatisfy(\.isHexDigit)
    }
}

enum NativeBuilderInputFailure: Error {
    case invalidManifest
    case invalidPackageIndex
    case invalidPackageClosure
    /// The linux-x86_64 role's host environment names no Swift toolchain.
}

/// The swift.org toolchain release the Linux build role compiles with, as
/// `swift-sdk/toolchain-inputs.json` pins it.
package struct LinuxToolchainPin: Decodable, Sendable {
    package struct Archive: Decodable, Sendable {
        package let sha256: String
    }

    package let snapshot: String
    package let linuxToolchain: Archive

    /// The release and its archive digest: what every artifact compiled on
    /// the Linux role records as the compiler that made it.
    package var compilerIdentity: String {
        "\(snapshot)-\(linuxToolchain.sha256.prefix(16))"
    }

    package static func load(from path: FilePath) throws -> Self {
        try JSONDecoder().decode(
            Self.self, from: Data(contentsOf: URL(fileURLWithPath: path.string)))
    }
}
