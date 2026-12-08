import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageContracts
import SystemPackage

extension AssembleLinuxNativePackagesAction {
    static func assembleArch(
        package: LinuxNativePackageManifest,
        root: FilePath,
        archive: FilePath,
        assemblerIdentity: ArtifactDigest,
        context: ActionContext
    ) async throws {
        let installedSize = try archInstalledSize(root: root, files: context.files)
        let metadata = root.appending(".PKGINFO")
        try context.files.write(
            Array(
                archPackageInfo(
                    package,
                    installedSize: installedSize
                ).utf8),
            to: metadata)
        try context.files.setPermissions(0o644, for: metadata)
        let buildInfo = root.appending(".BUILDINFO")
        try context.files.write(
            Array(
                archBuildInfo(
                    package,
                    assemblerIdentity: assemblerIdentity
                ).utf8),
            to: buildInfo)
        try context.files.setPermissions(0o644, for: buildInfo)
        let mtreeSource = root.appending(".MTREE.source")
        let mtree = root.appending(".MTREE")
        try context.files.write(
            Array(try archMTree(root: root, files: context.files).utf8),
            to: mtreeSource)
        try await requireSuccess(
            .named("gzip"),
            ["-n", "-9", mtreeSource.string],
            workingDirectory: root,
            environment: reproducibleEnvironment,
            context: context)
        try context.files.move(
            from: FilePath(mtreeSource.string + ".gz"),
            to: mtree)
        try context.files.setPermissions(0o644, for: mtree)
        try await requireSuccess(
            .named("tar"),
            [
                "--zstd", "--sort=name", "--mtime=@0", "--owner=0", "--group=0",
                "--numeric-owner", "--format=posix",
                "--pax-option=delete=atime,delete=ctime",
                #"--transform=s,^\./,,"#, "-cf", archive.string, ".",
            ],
            workingDirectory: root,
            environment: reproducibleEnvironment,
            context: context)
        try context.files.remove(metadata)
        try context.files.remove(buildInfo)
        try context.files.remove(mtree)
    }
}

package func archPackageInfo(
    _ package: LinuxNativePackageManifest,
    installedSize: UInt64
) -> String {
    var fields = [
        "pkgname = \(package.name.rawValue)",
        "pkgbase = \(package.name.rawValue)",
        "xdata = pkgtype=pkg",
        "pkgver = \(package.version)",
        "pkgdesc = \(package.summary)",
        "url = https://github.com/nucleus-os/nucleus",
        "builddate = 0",
        "packager = Nucleus Project",
        "size = \(installedSize)",
        "arch = \(package.architecture)",
        "license = Apache-2.0",
    ]
    fields += relationshipStrings(package).map { "depend = \($0)" }
    fields += package.conflicts.map { "conflict = \($0)" }
    fields += package.configurationFiles.map {
        "backup = \($0.dropFirst())"
    }
    return fields.joined(separator: "\n") + "\n"
}

package func archBuildInfo(
    _ package: LinuxNativePackageManifest,
    assemblerIdentity: ArtifactDigest
) -> String {
    [
        "format = 2",
        "pkgname = \(package.name.rawValue)",
        "pkgbase = \(package.name.rawValue)",
        "pkgver = \(package.version)",
        "pkgarch = \(package.architecture)",
        "packager = Nucleus Project",
        "builddate = 0",
        "buildtool = collider",
        "buildtoolver = \(assemblerIdentity.description)",
    ].joined(separator: "\n") + "\n"
}

func archInstalledSize(
    root: FilePath,
    files: ActionFileSystem
) throws -> UInt64 {
    try files.listRecursively(root).reduce(into: 0) { size, entry in
        switch entry.metadata.type {
        case .regular, .symbolicLink:
            let addition = size.addingReportingOverflow(entry.metadata.size)
            guard !addition.overflow else {
                throw LinuxNativePackageAssemblyFailure(
                    "Arch package installed size overflowed UInt64")
            }
            size = addition.partialValue
        case .directory:
            break
        case .other:
            throw LinuxNativePackageAssemblyFailure(
                "Arch package payload contains an unsupported file type: "
                    + entry.relativePath)
        }
    }
}

func archMTree(
    root: FilePath,
    files: ActionFileSystem
) throws -> String {
    let entries = try files.listRecursively(root).sorted {
        $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8)
    }
    var lines = ["#mtree"]
    for entry in entries {
        var fields = [
            "./\(mtreeEscaped(entry.relativePath))",
            "uid=0",
            "gid=0",
            "mode=\(octalMode(entry.metadata.permissions))",
        ]
        switch entry.metadata.type {
        case .regular:
            fields.append("type=file")
            fields.append("size=\(entry.metadata.size)")
            fields.append(
                "sha256digest=\(try files.digest(file: entry.path).hexadecimal)")
        case .directory:
            fields.append("type=dir")
        case .symbolicLink:
            fields.append("type=link")
            fields.append(
                "link=\(mtreeEscaped(try files.readSymbolicLink(entry.path)))")
        case .other:
            throw LinuxNativePackageAssemblyFailure(
                "Arch package payload contains an unsupported file type: "
                    + entry.relativePath)
        }
        lines.append(fields.joined(separator: " "))
    }
    return lines.joined(separator: "\n") + "\n"
}

func octalMode(_ value: UInt16) -> String {
    let digits = String(value & 0o7777, radix: 8)
    return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
}

func mtreeEscaped(_ value: String) -> String {
    value.utf8.map { byte -> String in
        switch byte {
        case 0x21...0x22, 0x24...0x3c, 0x3e...0x5b, 0x5d...0x7e:
            return String(UnicodeScalar(byte))
        default:
            let digits = String(byte, radix: 8)
            return "\\" + String(repeating: "0", count: 3 - digits.count) + digits
        }
    }.joined()
}
