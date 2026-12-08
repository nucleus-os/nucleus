import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageContracts
import SystemPackage

extension AssembleLinuxNativePackagesAction {
    func materialize(
        package: LinuxNativePackageManifest,
        cohort: LinuxNativePackageCohortManifest,
        runtimeManifest: LinuxDistributionPackageManifest,
        runtimePayload: FilePath,
        root: FilePath,
        files: ActionFileSystem
    ) throws {
        try files.remove(root)
        try files.createDirectory(root)
        switch package.name {
        case .runtime:
            try copyTree(
                runtimePayload,
                to: installedLinuxPackagePath(runtimeManifest.runtimeGeneration, in: root),
                files: files)
        case .session:
            for installation in runtimeManifest.installations
            where installation.kind != .tree {
                let destination = try installedLinuxPackagePath(
                    installation.destination,
                    in: root)
                try files.createDirectory(destination.removingLastComponent())
                switch installation.kind {
                case .file:
                    guard let contents = installation.contents else {
                        throw LinuxNativePackageAssemblyFailure(
                            "session file has no contents: \(installation.destination)")
                    }
                    try files.write(Array(contents.utf8), to: destination)
                    try files.setPermissions(0o644, for: destination)
                case .symbolicLink:
                    guard let target = installation.target else {
                        throw LinuxNativePackageAssemblyFailure(
                            "session symlink has no target: \(installation.destination)")
                    }
                    try files.replaceSymlink(at: destination, target: target)
                case .tree:
                    break
                }
            }
        case .developmentHost, .complete:
            guard let marker = package.ownedPaths.first else {
                throw LinuxNativePackageAssemblyFailure(
                    "meta package has no cohort marker")
            }
            let destination = try installedLinuxPackagePath(marker.path, in: root)
            try files.createDirectory(destination.removingLastComponent())
            try files.write(
                Array((cohort.canonicalVersion + "\n").utf8),
                to: destination)
            try files.setPermissions(marker.permissions ?? 0o644, for: destination)
        }
        try validateMaterializedRoot(package, root: root, files: files)
    }

    package static func assemble(
        package: LinuxNativePackageManifest,
        root: FilePath,
        archive: FilePath,
        workRoot: FilePath,
        assemblerIdentity: ArtifactDigest,
        stageRecorder: LinuxNativePackageStageRecorder,
        context: ActionContext
    ) async throws {
        switch package.family {
        case .debian:
            try await assembleDebian(
                package: package,
                root: root,
                archive: archive,
                workRoot: workRoot,
                stageRecorder: stageRecorder,
                context: context)
        case .rpm:
            try await assembleRPM(
                package: package,
                root: root,
                archive: archive,
                workRoot: workRoot,
                stageRecorder: stageRecorder,
                context: context)
        case .arch:
            try await assembleArch(
                package: package,
                root: root,
                archive: archive,
                assemblerIdentity: assemblerIdentity,
                context: context)
        }
    }

    package static func validate(
        package: LinuxNativePackageManifest,
        archive: FilePath,
        scratchRoot: FilePath,
        context: ActionContext
    ) async throws {
        let metadata: CommandResult
        let contents: CommandResult
        let configurationMetadata: String?
        let archBuildMetadata: String?
        let archMTreeMetadata: String?
        switch package.family {
        case .debian:
            metadata = try await requireSuccess(
                .named("dpkg-deb"),
                ["--field", archive.string, "Package", "Version", "Architecture"],
                context: context)
            contents = try await requireSuccess(
                .named("dpkg-deb"),
                ["--contents", archive.string],
                context: context)
            if package.configurationFiles.isEmpty {
                configurationMetadata = nil
            } else {
                configurationMetadata = try await requireSuccess(
                    .named("dpkg-deb"),
                    ["--info", archive.string, "conffiles"],
                    context: context
                ).standardOutput
            }
            archBuildMetadata = nil
            archMTreeMetadata = nil
        case .rpm:
            let queryDatabase = scratchRoot.appending("rpm-query-\(UUID().uuidString)")
            try context.files.createDirectory(queryDatabase)
            defer { try? context.files.remove(queryDatabase) }
            metadata = try await requireSuccess(
                .named("rpm"),
                [
                    "--dbpath", queryDatabase.string, "-qp", "--qf",
                    "%{NAME}\\n%{VERSION}-%{RELEASE}\\n%{ARCH}\\n", archive.string,
                ],
                context: context)
            contents = try await requireSuccess(
                .named("rpm"),
                [
                    "--dbpath", queryDatabase.string, "-qp", "--dump",
                    archive.string,
                ],
                context: context)
            configurationMetadata = nil
            archBuildMetadata = nil
            archMTreeMetadata = nil
        case .arch:
            let queryDatabase = scratchRoot.appending("pacman-query-\(UUID().uuidString)")
            try context.files.createDirectory(queryDatabase.appending("local"))
            defer { try? context.files.remove(queryDatabase) }
            _ = try await requireSuccess(
                .named("pacman"),
                [
                    "--dbpath", queryDatabase.string, "--query", "--info",
                    "--file", archive.string,
                ],
                context: context)
            metadata = try await requireSuccess(
                .named("tar"),
                ["--zstd", "-xOf", archive.string, ".PKGINFO"],
                context: context)
            contents = try await requireSuccess(
                .named("tar"),
                ["--zstd", "-tvf", archive.string],
                context: context)
            configurationMetadata = metadata.standardOutput
            archBuildMetadata = try await requireSuccess(
                .named("tar"),
                ["--zstd", "-xOf", archive.string, ".BUILDINFO"],
                context: context
            ).standardOutput
            let inspection = scratchRoot.appending("arch-inspection-\(UUID().uuidString)")
            try context.files.remove(inspection)
            try context.files.createDirectory(inspection)
            defer { try? context.files.remove(inspection) }
            try await requireSuccess(
                .named("tar"),
                [
                    "--zstd", "-xf", archive.string, "-C", inspection.string,
                    ".MTREE",
                ],
                context: context)
            archMTreeMetadata = try await requireSuccess(
                .named("gzip"),
                ["-dc", inspection.appending(".MTREE").string],
                context: context
            ).standardOutput
        }
        for required in [package.name.rawValue, package.version, package.architecture] {
            guard metadata.standardOutput.contains(required) else {
                throw LinuxNativePackageAssemblyFailure(
                    "native package metadata is missing \(required): \(archive)")
            }
        }
        if package.family == .arch {
            guard archBuildMetadata?.contains("format = 2") == true,
                archBuildMetadata?.contains("buildtool = collider") == true,
                metadata.standardOutput.contains("xdata = pkgtype=pkg"),
                metadata.standardOutput.range(
                    of: #"(?m)^size = [1-9][0-9]*$"#,
                    options: .regularExpression) != nil,
                archMTreeMetadata?.hasPrefix("#mtree\n") == true
            else {
                throw LinuxNativePackageAssemblyFailure(
                    "Arch package metadata is incomplete: \(archive)")
            }
        }
        let archiveEntries = try parseLinuxNativePackageArchiveEntries(
            family: package.family,
            contents: contents.standardOutput)
        for path in package.ownedPaths {
            guard let entry = archiveEntries[path.path] else {
                throw LinuxNativePackageAssemblyFailure(
                    "native package archive is missing \(path.path): \(archive)")
            }
            guard entry.kind == path.kind, entry.rootOwned else {
                throw LinuxNativePackageAssemblyFailure(
                    "native package archive has incorrect type or ownership for "
                        + "\(path.path): \(entry.raw)")
            }
            if let permissions = path.permissions,
                entry.permissions != permissions
            {
                throw LinuxNativePackageAssemblyFailure(
                    "native package archive has mode "
                        + "\(String(entry.permissions, radix: 8)) for \(path.path), "
                        + "expected \(String(permissions, radix: 8)): \(entry.raw)")
            }
            if entry.symbolicLinkTarget != path.symbolicLinkTarget {
                throw LinuxNativePackageAssemblyFailure(
                    "native package archive has the wrong symlink target for "
                        + "\(path.path): \(entry.raw)")
            }
            if path.configurationFile {
                let configured =
                    switch package.family {
                    case .debian:
                        configurationMetadata?.split(separator: "\n").contains {
                            String($0).trimmingCharacters(in: .whitespaces)
                                == path.path
                        } == true
                    case .rpm:
                        entry.configurationFile
                    case .arch:
                        configurationMetadata?.contains(
                            "backup = \(path.path.dropFirst())") == true
                    }
                guard configured else {
                    throw LinuxNativePackageAssemblyFailure(
                        "native package archive lost configuration-file semantics for "
                            + path.path)
                }
            }
            if package.family == .arch {
                let mtreePath = "./\(mtreeEscaped(String(path.path.dropFirst())))"
                guard
                    let mtreeEntry = archMTreeMetadata?.split(separator: "\n")
                        .first(where: { $0.hasPrefix(mtreePath + " ") })
                else {
                    throw LinuxNativePackageAssemblyFailure(
                        "Arch mtree is missing \(path.path)")
                }
                if let permissions = path.permissions {
                    guard mtreeEntry.contains("mode=\(octalMode(permissions))") else {
                        throw LinuxNativePackageAssemblyFailure(
                            "Arch mtree has the wrong mode for \(path.path)")
                    }
                }
                if let target = path.symbolicLinkTarget {
                    guard mtreeEntry.contains("link=\(mtreeEscaped(target))") else {
                        throw LinuxNativePackageAssemblyFailure(
                            "Arch mtree has the wrong link target for \(path.path)")
                    }
                }
            }
        }
    }

}

extension LinuxDistributionFamily {
    package var assemblyStage: LinuxNativePackageStage {
        switch self {
        case .debian: .debianAssembly
        case .rpm: .rpmAssembly
        case .arch: .archAssembly
        }
    }

    package var validationStage: LinuxNativePackageStage {
        switch self {
        case .debian: .debianValidation
        case .rpm: .rpmValidation
        case .arch: .archValidation
        }
    }
}

package func linuxNativePackageLogicalByteCount(
    at path: FilePath,
    files: ActionFileSystem
) throws -> UInt64 {
    guard let root = try files.metadataWithoutFollowingSymlinks(for: path) else {
        throw LinuxNativePackageAssemblyFailure(
            "could not measure missing package stage input: \(path)")
    }
    switch root.type {
    case .regular, .symbolicLink:
        return root.size
    case .directory:
        return try files.listRecursively(path).reduce(into: 0) { total, entry in
            if entry.metadata.type == .regular
                || entry.metadata.type == .symbolicLink
            {
                total &+= entry.metadata.size
            }
        }
    case .other:
        return 0
    }
}

package struct ValidatedLinuxNativePackageGeneration: Sendable {
    package let target: String
    package let root: FilePath
    package let publication: LinuxNativePackageCohortPublication
}

@discardableResult
package func validateLinuxNativePackagePublication(
    architecture: PlatformArchitecture,
    outputRoot: FilePath,
    files: ActionFileSystem
) throws -> ValidatedLinuxNativePackageGeneration {
    let current = outputRoot.appending("current")
    guard
        try files.metadataWithoutFollowingSymlinks(for: current)?.type
            == .symbolicLink
    else {
        throw LinuxNativePackageAssemblyFailure(
            "package cohort publication is missing")
    }
    let target = try files.readSymbolicLink(current)
    guard
        target.range(
            of: #"^generations/sha256-[0-9a-f]{64}$"#,
            options: .regularExpression) != nil
    else {
        throw LinuxNativePackageAssemblyFailure(
            "package cohort is not content addressed")
    }
    let generation = outputRoot.appending(target)
    let digest = try files.digest(tree: generation)
    guard target == "generations/sha256-\(digest.hexadecimal)" else {
        throw LinuxNativePackageAssemblyFailure(
            "package cohort digest does not match its contents")
    }
    let manifest: LinuxNativePackageCohortPublication = try decodeJSON(
        files.read(generation.appending("linux-native-package-cohort.json")))
    guard manifest.architecture == architecture,
        manifest.products.count
            == LinuxDistributionFamily.allCases.count
            * (LinuxNativePackageName.allCases.count + 1)
    else {
        throw LinuxNativePackageAssemblyFailure(
            "package cohort publication is incomplete")
    }
    for product in manifest.products {
        let archive = generation.appending(product.archive)
        guard try files.digest(file: archive) == product.archiveDigest else {
            throw LinuxNativePackageAssemblyFailure(
                "published native package was substituted: \(product.archive)")
        }
        let envelopeName =
            if let package = product.package {
                "\(package.rawValue)-\(product.family.rawValue).product.json"
            } else {
                "\(product.family.rawValue)-cohort.product.json"
            }
        let envelope: ProductArtifactEnvelope = try decodeJSON(
            files.read(generation.appending("manifests/\(envelopeName)")))
        guard envelope.identity == product.productArtifact,
            envelope.manifest.archiveDigest == product.archiveDigest
        else {
            throw LinuxNativePackageAssemblyFailure(
                "native package product envelope was substituted: \(product.archive)")
        }
        try ProductArtifactBuilder.validateEnvelope(
            envelope,
            payloadRoot: generation.appending("product-payloads").appending(
                product.productArtifact.rawValue.hexadecimal),
            archive: archive)
    }
    return ValidatedLinuxNativePackageGeneration(
        target: target,
        root: generation,
        publication: manifest)
}

package func validateLinuxNativePackagePublication(
    architecture: PlatformArchitecture,
    outputRoot: FilePath,
    productStoreRoot: FilePath,
    files: ActionFileSystem
) throws {
    let generation = try validateLinuxNativePackagePublication(
        architecture: architecture,
        outputRoot: outputRoot,
        files: files)
    let store = LocalProductArtifactStore(root: productStoreRoot)
    for product in generation.publication.products {
        let envelopeName = linuxNativePackageEnvelopeName(product)
        let envelope: ProductArtifactEnvelope = try decodeJSON(
            files.read(generation.root.appending("manifests/\(envelopeName)")))
        let stored = try store.validatedArtifact(
            product.productArtifact,
            provenance: envelope.provenanceIdentity)
        guard stored.envelope == envelope else {
            throw LinuxNativePackageAssemblyFailure(
                "native package product store envelope was substituted: "
                    + product.archive)
        }
    }
}

package func linuxNativePackageEnvelopeName(
    _ product: LinuxNativePackageCohortPublication.Product
) -> String {
    if let package = product.package {
        "\(package.rawValue)-\(product.family.rawValue).product.json"
    } else {
        "\(product.family.rawValue)-cohort.product.json"
    }
}

package struct LinuxNativePackageArchiveEntry: Equatable, Sendable {
    package let path: String
    package let kind: LinuxNativePackagePathKind
    package let permissions: UInt16
    package let rootOwned: Bool
    package let symbolicLinkTarget: String?
    package let configurationFile: Bool
    package let raw: String
}

package func parseLinuxNativePackageArchiveEntries(
    family: LinuxDistributionFamily,
    contents: String
) throws -> [String: LinuxNativePackageArchiveEntry] {
    var entries: [String: LinuxNativePackageArchiveEntry] = [:]
    for rawLine in contents.split(separator: "\n") {
        let raw = String(rawLine)
        let entry: LinuxNativePackageArchiveEntry?
        switch family {
        case .debian, .arch:
            entry = try parseTarArchiveEntry(
                raw,
                numericRootOwnership: family == .arch)
        case .rpm:
            entry = try parseRPMArchiveEntry(raw)
        }
        guard let entry else { continue }
        guard entries.updateValue(entry, forKey: entry.path) == nil else {
            throw LinuxNativePackageAssemblyFailure(
                "native package archive contains duplicate entry: \(entry.path)")
        }
    }
    return entries
}

func parseTarArchiveEntry(
    _ raw: String,
    numericRootOwnership: Bool
) throws -> LinuxNativePackageArchiveEntry? {
    guard raw.count >= 10 else { return nil }
    let modeToken = String(raw.prefix(10))
    let kind: LinuxNativePackagePathKind
    switch modeToken.first {
    case "-": kind = .file
    case "d": kind = .tree
    case "l": kind = .symbolicLink
    default: return nil
    }
    let owner = raw.dropFirst(10).split(whereSeparator: { $0.isWhitespace }).first
    let pathAndTarget: String
    if let pathMarker = raw.range(of: " ./") {
        pathAndTarget = String(raw[raw.index(after: pathMarker.lowerBound)...])
    } else if let path = raw.split(whereSeparator: { $0.isWhitespace }).last {
        pathAndTarget = String(path)
    } else {
        return nil
    }
    var archivedPath = pathAndTarget
    let target: String?
    if let arrow = raw.range(of: " -> ") {
        target = String(raw[arrow.upperBound...])
        if let pathMarker = raw.range(of: " ./") {
            archivedPath = String(
                raw[raw.index(after: pathMarker.lowerBound)..<arrow.lowerBound])
        } else {
            guard
                let path = raw[..<arrow.lowerBound].split(whereSeparator: {
                    $0.isWhitespace
                }).last
            else { return nil }
            archivedPath = String(path)
        }
    } else {
        target = nil
    }
    if archivedPath.hasSuffix("/") { archivedPath.removeLast() }
    if archivedPath.hasPrefix("./") { archivedPath.removeFirst(2) }
    guard !archivedPath.isEmpty, archivedPath != "." else { return nil }
    let path = "/" + archivedPath
    return LinuxNativePackageArchiveEntry(
        path: path,
        kind: kind,
        permissions: try symbolicMode(modeToken),
        rootOwned:
            owner.map(String.init)
            == (numericRootOwnership ? "0/0" : "root/root"),
        symbolicLinkTarget: target,
        configurationFile: false,
        raw: raw)
}

func symbolicMode(_ value: String) throws -> UInt16 {
    let characters = Array(value)
    guard characters.count == 10 else {
        throw LinuxNativePackageAssemblyFailure(
            "archive entry has an invalid symbolic mode: \(value)")
    }
    var mode: UInt16 = 0
    let permissions: [(Int, Character, UInt16)] = [
        (1, "r", 0o400), (2, "w", 0o200), (4, "r", 0o040),
        (5, "w", 0o020), (7, "r", 0o004), (8, "w", 0o002),
    ]
    for (index, expected, bit) in permissions where characters[index] == expected {
        mode |= bit
    }
    if "xs".contains(characters[3]) { mode |= 0o100 }
    if "xs".contains(characters[6]) { mode |= 0o010 }
    if "xt".contains(characters[9]) { mode |= 0o001 }
    if "sS".contains(characters[3]) { mode |= 0o4000 }
    if "sS".contains(characters[6]) { mode |= 0o2000 }
    if "tT".contains(characters[9]) { mode |= 0o1000 }
    let permitted: [Set<Character>] = [
        ["r", "-"], ["w", "-"], ["x", "s", "S", "-"],
        ["r", "-"], ["w", "-"], ["x", "s", "S", "-"],
        ["r", "-"], ["w", "-"], ["x", "t", "T", "-"],
    ]
    for index in 1..<10 where !permitted[index - 1].contains(characters[index]) {
        throw LinuxNativePackageAssemblyFailure(
            "archive entry has an invalid symbolic mode: \(value)")
    }
    return mode
}

package func nativeArchiveName(_ package: LinuxNativePackageManifest) -> String {
    switch package.family {
    case .debian:
        "\(package.name.rawValue)_\(package.version)_\(package.architecture).deb"
    case .rpm:
        "\(package.name.rawValue)-\(package.version).\(package.architecture).rpm"
    case .arch:
        "\(package.name.rawValue)-\(package.version)-\(package.architecture).pkg.tar.zst"
    }
}

func relationshipStrings(_ package: LinuxNativePackageManifest) -> [String] {
    package.relationships.map { relationship in
        guard relationship.requirement == .exactCohort,
            let version = relationship.version
        else { return relationship.package }
        switch package.family {
        case .debian: return "\(relationship.package) (= \(version))"
        case .rpm: return "\(relationship.package) = \(version)"
        case .arch: return "\(relationship.package)=\(version)"
        }
    }
}

func validateMaterializedRoot(
    _ package: LinuxNativePackageManifest,
    root: FilePath,
    files: ActionFileSystem
) throws {
    for path in package.ownedPaths {
        let installed = try installedLinuxPackagePath(path.path, in: root)
        guard let metadata = try files.metadataWithoutFollowingSymlinks(for: installed)
        else {
            throw LinuxNativePackageAssemblyFailure(
                "package root is missing declared path: \(path.path)")
        }
        let expected: ActionFileSystem.FileType =
            switch path.kind {
            case .file: .regular
            case .symbolicLink: .symbolicLink
            case .tree: .directory
            }
        guard metadata.type == expected else {
            throw LinuxNativePackageAssemblyFailure(
                "package path has wrong type: \(path.path)")
        }
        if let permissions = path.permissions,
            metadata.permissions & 0o7777 != permissions
        {
            throw LinuxNativePackageAssemblyFailure(
                "package path has wrong permissions: \(path.path) expected "
                    + "\(String(permissions, radix: 8)), found "
                    + "\(String(metadata.permissions & 0o7777, radix: 8))")
        }
        if let target = path.symbolicLinkTarget,
            try files.readSymbolicLink(installed) != target
        {
            throw LinuxNativePackageAssemblyFailure(
                "package symlink has wrong target: \(path.path)")
        }
    }
}

func copyTree(
    _ source: FilePath,
    to destination: FilePath,
    files: ActionFileSystem
) throws {
    try files.createDirectory(destination.removingLastComponent())
    try files.copyTree(from: source, to: destination)
}

let reproducibleEnvironment = [
    "LANG": "C.UTF-8",
    "LC_ALL": "C.UTF-8",
    "SOURCE_DATE_EPOCH": "0",
]

let rpmSourceDateEpoch = "1"

@discardableResult
func requireSuccess(
    _ executable: CommandSpec.Executable,
    _ arguments: [String],
    workingDirectory: FilePath? = nil,
    environment: [String: String] = [:],
    context: ActionContext
) async throws -> CommandResult {
    let result = try await context.commands.execute(
        CommandSpec(
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory ?? FilePath("/"),
            environment: environment,
            output: .captured(limit: 4 * 1_024 * 1_024)))
    guard result.succeeded else {
        throw result.executionFailure(
            reason: "Linux native package command failed")
    }
    return result
}

func encodedJSON<T: Encodable>(_ value: T) throws -> [UInt8] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [
        .prettyPrinted, .sortedKeys, .withoutEscapingSlashes,
    ]
    var bytes = Array(try encoder.encode(value))
    bytes.append(0x0a)
    return bytes
}

func decodeJSON<T: Decodable>(_ bytes: [UInt8]) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(bytes))
}

struct LinuxNativePackageAssemblyFailure: Error,
    CustomStringConvertible, Sendable
{
    let description: String

    init(_ description: String) {
        self.description = "Linux native package assembly failed: \(description)"
    }
}
