import ColliderCore
import Foundation
import SystemPackage

/// The linux-x86_64 role's stand-in for the builder environmentRecord: a record of the
/// host environment its Linux work builds from.
///
/// The record names the Ubuntu release, the Swift compiler by the digest of its
/// frontend, the Android NDK by its `source.properties`, and the installed
/// version of every package `tools/linux-packages.txt` declares. The image-ID
/// output carries the record's digest in an image ID's form, so every task that
/// consumes the builder image consumes the environment, and a changed package
/// or toolchain changes their identities as a new image would.
struct RecordLinuxHostEnvironmentAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let record: FilePath
        let environmentRecord: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: record)
            encoder.append(path: environmentRecord)
        }
    }

    static let kind: ActionKind = "linux-host.record-environment"

    static let osRelease: FilePath = "/usr/lib/os-release"
    static let dpkgStatus: FilePath = "/var/lib/dpkg/status"

    let packageList: FilePath
    let swiftToolchain: FilePath
    let androidNDK: FilePath?
    let record: FilePath
    let environmentRecord: FilePath
    let ccache: FilePath

    var identity: Identity { Identity(record: record, environmentRecord: environmentRecord) }

    var requirements: ActionRequirements {
        var effects = [
            ActionEffect(.read, scope: .input(packageList)),
            ActionEffect(.read, scope: .input(Self.osRelease)),
            ActionEffect(.read, scope: .input(Self.dpkgStatus)),
            ActionEffect(.read, scope: .input(swiftToolchain)),
            ActionEffect(.readWrite, scope: .output(record)),
            ActionEffect(.readWrite, scope: .output(environmentRecord)),
            ActionEffect(.readWrite, scope: .scratch(ccache)),
        ]
        if let androidNDK {
            effects.append(ActionEffect(.read, scope: .input(androidNDK)))
        }
        return ActionRequirements(
            effects: effects,
            executionPlatform: .linuxX86_64Native,
            artifactTarget: .linuxX86_64)
    }

    func execute(in context: ActionContext) async throws {
        let files = context.files
        var lines: [String] = []

        let release = Self.fields(String(decoding: try files.read(Self.osRelease), as: UTF8.self))
        guard release["ID"] == "ubuntu", let version = release["VERSION_ID"] else {
            throw RecordLinuxHostEnvironmentFailure.unsupportedDistribution
        }
        lines.append("ubuntu \(version)")

        let frontend = swiftToolchain.appending("usr/bin/swift-frontend")
        lines.append("swift-frontend \(try files.digest(file: frontend))")

        if let androidNDK {
            let properties = androidNDK.appending("source.properties")
            lines.append("android-ndk \(try files.digest(file: properties))")
        }

        let declared = String(decoding: try files.read(packageList), as: UTF8.self)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        let installed = Self.installedVersions(
            String(decoding: try files.read(Self.dpkgStatus), as: UTF8.self))
        for package in declared.sorted() {
            guard let version = installed[package] else {
                throw RecordLinuxHostEnvironmentFailure.missingPackage(package)
            }
            lines.append("package \(package) \(version)")
        }

        let contents = Array((lines.joined(separator: "\n") + "\n").utf8)
        try files.createDirectory(record.removingLastComponent())
        try files.write(contents, to: record)
        let digest = ArtifactDigest.sha256(contents)
        try files.write(Array("sha256:\(digest.hexadecimal)\n".utf8), to: environmentRecord)
        try files.createDirectory(ccache)
    }

    /// `KEY=value` lines, unquoting values.
    static func fields(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let value = line[line.index(after: equals)...]
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            fields[String(line[..<equals])] = value
        }
        return fields
    }

    /// The version of every installed package in dpkg's status database.
    static func installedVersions(_ status: String) -> [String: String] {
        var versions: [String: String] = [:]
        for stanza in status.components(separatedBy: "\n\n") {
            var package: String?
            var version: String?
            var installed = false
            for line in stanza.split(separator: "\n") {
                if line.hasPrefix("Package: ") {
                    package = String(line.dropFirst("Package: ".count))
                } else if line.hasPrefix("Version: ") {
                    version = String(line.dropFirst("Version: ".count))
                } else if line.hasPrefix("Status: ") {
                    installed = line.hasSuffix(" installed")
                }
            }
            if let package, let version, installed {
                versions[package] = version
            }
        }
        return versions
    }
}

enum RecordLinuxHostEnvironmentFailure: Error, CustomStringConvertible {
    case unsupportedDistribution
    case missingPackage(String)

    var description: String {
        switch self {
        case .unsupportedDistribution:
            "the linux-x86_64 build role builds on Ubuntu"
        case .missingPackage(let package):
            "\(package) is declared in tools/linux-packages.txt but not installed; "
                + "run collider-setup.sh"
        }
    }
}
