import ColliderCore
import Foundation
import SystemPackage

package enum LinuxNativePackageName: String, CaseIterable, Codable, Hashable, Sendable {
    case runtime = "nucleus-runtime"
    case session = "nucleus-session"
    case developmentHost = "nucleus-development-host"
    case complete = "nucleus"

    package static let controlOnly: [LinuxNativePackageName] = [
        .session, .developmentHost, .complete,
    ]

    package var isControlOnly: Bool {
        Self.controlOnly.contains(self)
    }
}

package enum LinuxNativePackagePathKind: String, Codable, Sendable {
    case file
    case symbolicLink = "symbolic-link"
    case tree
}

package struct LinuxNativePackageOwnedPath: Codable, Equatable, Sendable {
    package let path: String
    package let kind: LinuxNativePackagePathKind
    package let permissions: UInt16?
    package let symbolicLinkTarget: String?
    package let configurationFile: Bool

    package init(
        path: String,
        kind: LinuxNativePackagePathKind,
        permissions: UInt16? = nil,
        symbolicLinkTarget: String? = nil,
        configurationFile: Bool = false
    ) {
        self.path = path
        self.kind = kind
        self.permissions = permissions
        self.symbolicLinkTarget = symbolicLinkTarget
        self.configurationFile = configurationFile
    }
}

package struct LinuxNativePackageRelationship: Codable, Equatable, Sendable {
    package enum Requirement: String, Codable, Sendable {
        case exactCohort = "exact-cohort"
        case runtimeCapability = "runtime-capability"
    }

    package let package: String
    package let requirement: Requirement
    package let version: String?

    package init(
        package: String,
        requirement: Requirement,
        version: String? = nil
    ) {
        self.package = package
        self.requirement = requirement
        self.version = version
    }
}

package struct LinuxNativePackageManifest: Codable, Equatable, Sendable {
    package let family: LinuxDistributionFamily
    package let name: LinuxNativePackageName
    package let version: String
    package let architecture: String
    package let summary: String
    package let relationships: [LinuxNativePackageRelationship]
    package let conflicts: [String]
    package let ownedPaths: [LinuxNativePackageOwnedPath]

    package init(
        family: LinuxDistributionFamily,
        name: LinuxNativePackageName,
        version: String,
        architecture: String,
        summary: String,
        relationships: [LinuxNativePackageRelationship],
        conflicts: [String],
        ownedPaths: [LinuxNativePackageOwnedPath]
    ) {
        self.family = family
        self.name = name
        self.version = version
        self.architecture = architecture
        self.summary = summary
        self.relationships = relationships
        self.conflicts = conflicts
        self.ownedPaths = ownedPaths
    }

    package var configurationFiles: [String] {
        ownedPaths.filter(\.configurationFile).map(\.path).sorted()
    }
}

package struct LinuxNativePackageCohortManifest: Codable, Equatable, Sendable {
    package let family: LinuxDistributionFamily
    package let canonicalVersion: String
    package let architecture: PlatformArchitecture
    package let runtimeArtifactDigest: ArtifactDigest
    package let packages: [LinuxNativePackageManifest]

    package init(
        family: LinuxDistributionFamily,
        canonicalVersion: String,
        architecture: PlatformArchitecture,
        runtimeArtifactDigest: ArtifactDigest,
        packages: [LinuxNativePackageManifest]
    ) {
        self.family = family
        self.canonicalVersion = canonicalVersion
        self.architecture = architecture
        self.runtimeArtifactDigest = runtimeArtifactDigest
        self.packages = packages
    }
}

package struct LinuxNativePackageCohortContract: Sendable {
    package let manifest: LinuxNativePackageCohortManifest

    package init(
        runtime: LinuxDistributionPackageManifest,
        architecture: PlatformArchitecture
    ) throws {
        guard
            runtime.architecture
                == runtime.family.packageArchitecture(architecture),
            runtime.artifactDigest.hasPrefix("sha256:"),
            let runtimeDigest = ArtifactDigest(
                sha256Hex: String(runtime.artifactDigest.dropFirst("sha256:".count)))
        else {
            throw LinuxNativePackageContractFailure(
                "runtime package input does not describe its target")
        }
        var versionIdentity = IdentityEncoder()
        versionIdentity.append("linux-native-package-cohort")
        versionIdentity.append(digest: runtimeDigest)
        let versionDigest = ArtifactDigest.sha256(versionIdentity.bytes)
        let canonicalVersion =
            "0.0.0-dev."
            + String(versionDigest.hexadecimal.prefix(16))
        let familyVersion = Self.packageVersion(
            canonicalVersion: canonicalVersion,
            family: runtime.family)
        let exactPackages: [LinuxNativePackageName] = [.runtime, .session]
        let exactRelationships = exactPackages.map {
            LinuxNativePackageRelationship(
                package: $0.rawValue,
                requirement: .exactCohort,
                version: familyVersion)
        }
        let runtimeRelationships = runtime.dependencies.map {
            LinuxNativePackageRelationship(
                package: $0,
                requirement: .runtimeCapability)
        }
        let runtimeGeneration = runtime.runtimeGeneration
        let packages = [
            LinuxNativePackageManifest(
                family: runtime.family,
                name: .runtime,
                version: familyVersion,
                architecture: runtime.architecture,
                summary: "Nucleus immutable Linux runtime",
                relationships: runtimeRelationships,
                conflicts: [],
                ownedPaths: [
                    LinuxNativePackageOwnedPath(
                        path: runtimeGeneration,
                        kind: .tree)
                ]),
            LinuxNativePackageManifest(
                family: runtime.family,
                name: .session,
                version: familyVersion,
                architecture: Self.neutralArchitecture(for: runtime.family),
                summary: "Nucleus login-session integration",
                relationships: [
                    LinuxNativePackageRelationship(
                        package: LinuxNativePackageName.runtime.rawValue,
                        requirement: .exactCohort,
                        version: familyVersion)
                ],
                conflicts: [],
                ownedPaths: runtime.installations.filter {
                    $0.kind != .tree
                }.map {
                    LinuxNativePackageOwnedPath(
                        path: $0.destination,
                        kind: LinuxNativePackagePathKind($0.kind),
                        symbolicLinkTarget: $0.target,
                        configurationFile: $0.destination == "/etc/pam.d/nucleus")
                }),
            LinuxNativePackageManifest(
                family: runtime.family,
                name: .developmentHost,
                version: familyVersion,
                architecture: Self.neutralArchitecture(for: runtime.family),
                summary: "Host capabilities for Nucleus development generations",
                relationships: runtimeRelationships,
                conflicts: [],
                ownedPaths: [
                    LinuxNativePackageOwnedPath(
                        path: "/usr/share/nucleus/package-cohorts/development-host",
                        kind: .file,
                        permissions: 0o644)
                ]),
            LinuxNativePackageManifest(
                family: runtime.family,
                name: .complete,
                version: familyVersion,
                architecture: Self.neutralArchitecture(for: runtime.family),
                summary: "Complete Nucleus installation",
                relationships: exactRelationships,
                conflicts: [],
                ownedPaths: [
                    LinuxNativePackageOwnedPath(
                        path: "/usr/share/nucleus/package-cohorts/complete",
                        kind: .file,
                        permissions: 0o644)
                ]),
        ]
        manifest = LinuxNativePackageCohortManifest(
            family: runtime.family,
            canonicalVersion: canonicalVersion,
            architecture: architecture,
            runtimeArtifactDigest: runtimeDigest,
            packages: packages)
        try validate()
    }

    package func validate() throws {
        guard
            manifest.packages.map(\.name) == [
                .runtime, .session, .developmentHost, .complete,
            ]
        else {
            throw LinuxNativePackageContractFailure(
                "native package cohort is incomplete or unordered")
        }
        var owners: [String: LinuxNativePackageName] = [:]
        for package in manifest.packages {
            guard package.family == manifest.family,
                package.version
                    == Self.packageVersion(
                        canonicalVersion: manifest.canonicalVersion,
                        family: manifest.family)
            else {
                throw LinuxNativePackageContractFailure(
                    "native package does not match its cohort")
            }
            for relationship in package.relationships
            where relationship.requirement == .exactCohort {
                guard relationship.version == package.version else {
                    throw LinuxNativePackageContractFailure(
                        "cohort relationship is not exact: \(relationship.package)")
                }
            }
            for path in package.ownedPaths {
                _ = try validatedLinuxPackageAbsolutePath(path.path)
                if let previous = owners.updateValue(package.name, forKey: path.path) {
                    throw LinuxNativePackageContractFailure(
                        "\(previous.rawValue) and \(package.name.rawValue) both own \(path.path)"
                    )
                }
                if path.kind == .symbolicLink {
                    guard let target = path.symbolicLinkTarget,
                        path.permissions == nil
                    else {
                        throw LinuxNativePackageContractFailure(
                            "package symlink metadata is invalid: \(path.path)")
                    }
                    try validateLinuxPackageSymlinkTarget(
                        target,
                        at: path.path)
                } else if path.symbolicLinkTarget != nil {
                    throw LinuxNativePackageContractFailure(
                        "non-symlink package path declares a target: \(path.path)")
                }
            }
        }
    }

    package static func packageVersion(
        canonicalVersion: String,
        family: LinuxDistributionFamily
    ) -> String {
        switch family {
        case .debian:
            canonicalVersion.replacingOccurrences(of: "-dev.", with: "~dev.")
        case .rpm:
            canonicalVersion.replacingOccurrences(of: "-dev.", with: ".dev.")
                + "-1"
        case .arch:
            canonicalVersion.replacingOccurrences(of: "-dev.", with: ".dev.")
                + "-1"
        }
    }

    private static func neutralArchitecture(
        for family: LinuxDistributionFamily
    ) -> String {
        switch family {
        case .debian: "all"
        case .rpm: "noarch"
        case .arch: "any"
        }
    }

}

package func validateRuntimePackageInput(
    _ manifest: LinuxDistributionPackageManifest,
    activeGeneration: String,
    activeDigest: ArtifactDigest
) throws {
    for installation in manifest.installations {
        _ = try validatedLinuxPackageAbsolutePath(installation.destination)
        if installation.kind == .symbolicLink {
            guard let target = installation.target else {
                throw LinuxNativePackageContractFailure(
                    "runtime package symlink has no target: \(installation.destination)")
            }
            try validateLinuxPackageSymlinkTarget(
                target,
                at: installation.destination)
        }
    }
    for removal in manifest.removals {
        _ = try validatedLinuxPackageAbsolutePath(removal)
    }
    let generation = "/opt/nucleus/generations/\(activeGeneration)"
    guard manifest.artifactDigest == activeDigest.description,
        manifest.runtimeRoot == LinuxDistributionFamily.runtimeRoot,
        manifest.runtimeGeneration == generation,
        manifest.installations.contains(where: {
            $0.kind == .tree && $0.destination == generation
        }),
        manifest.installations.contains(where: {
            $0.kind == .symbolicLink
                && $0.destination == LinuxDistributionFamily.runtimeRoot
                && $0.target == generation
        })
    else {
        throw LinuxNativePackageContractFailure(
            "runtime package manifest does not bind the active immutable payload")
    }
}

package func validatedLinuxPackageAbsolutePath(_ value: String) throws -> FilePath {
    let components = value.split(
        separator: "/",
        omittingEmptySubsequences: false)
    let path = FilePath(value)
    guard value != "/", value.hasPrefix("/"), !value.hasSuffix("/"),
        !value.contains("//"),
        !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
        !value.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
        components.first?.isEmpty == true,
        components.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
        path.isAbsolute,
        path.isLexicallyNormal
    else {
        throw LinuxNativePackageContractFailure(
            "package owns an unsafe path: \(value)")
    }
    return path
}

package func validateLinuxPackageSymlinkTarget(
    _ target: String,
    at linkPath: String
) throws {
    let root = FilePath("/package-root")
    let installedLink = try installedLinuxPackagePath(linkPath, in: root)
    let targetPath = FilePath(target)
    let components = target.split(
        separator: "/",
        omittingEmptySubsequences: false)
    guard !target.isEmpty, target != ".", target != "..",
        !target.hasSuffix("/"), !target.hasSuffix("/.."),
        !target.contains("//"),
        !target.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
        !target.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
        components.allSatisfy({ $0 != "." }),
        targetPath.string == target,
        targetPath.isLexicallyNormal
    else {
        throw LinuxNativePackageContractFailure(
            "package symlink has an unsafe target: \(linkPath) -> \(target)")
    }
    let resolved: FilePath
    if targetPath.isAbsolute {
        resolved = try installedLinuxPackagePath(target, in: root)
    } else {
        resolved = installedLink.removingLastComponent().appending(target)
            .lexicallyNormalized()
    }
    guard resolved != root, resolved.isContained(in: root) else {
        throw LinuxNativePackageContractFailure(
            "package symlink escapes its staging root: \(linkPath) -> \(target)")
    }
}

package func installedLinuxPackagePath(
    _ absolute: String,
    in root: FilePath
) throws -> FilePath {
    let path = try validatedLinuxPackageAbsolutePath(absolute)
    let normalizedRoot = root.lexicallyNormalized()
    let installed = normalizedRoot.appending(path.components).lexicallyNormalized()
    guard installed != normalizedRoot, installed.isContained(in: normalizedRoot) else {
        throw LinuxNativePackageContractFailure(
            "package path escapes its staging root: \(absolute)")
    }
    return installed
}

extension LinuxNativePackagePathKind {
    fileprivate init(_ kind: LinuxPackageInstallation.Kind) {
        switch kind {
        case .file: self = .file
        case .symbolicLink: self = .symbolicLink
        case .tree: self = .tree
        }
    }
}

private struct LinuxNativePackageContractFailure: Error,
    CustomStringConvertible, Sendable
{
    let description: String

    init(_ description: String) {
        self.description = "Linux native package contract failed: \(description)"
    }
}
