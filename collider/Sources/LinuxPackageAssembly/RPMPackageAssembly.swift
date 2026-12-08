import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageContracts
import SystemPackage

extension AssembleLinuxNativePackagesAction {
    static func assembleRPM(
        package: LinuxNativePackageManifest,
        root: FilePath,
        archive: FilePath,
        workRoot: FilePath,
        stageRecorder: LinuxNativePackageStageRecorder,
        context: ActionContext
    ) async throws {
        let top = workRoot.appending("rpm-\(package.name.rawValue)")
        let sources = top.appending("SOURCES")
        let sourceRoot = sources.appending("root")
        try context.files.remove(top)
        for name in [
            "BUILD", "BUILDROOT", "RPMS", "SOURCES", "SPECS", "SRPMS",
            "rpmdb", "tmp",
        ] {
            try context.files.createDirectory(top.appending(name))
        }
        let sourceInputByteCount = try linuxNativePackageLogicalByteCount(
            at: root,
            files: context.files)
        let sourceViewStart = ContinuousClock().now
        try context.files.replaceSymlink(at: sourceRoot, target: root.string)
        let sourceViewByteCount = sourceInputByteCount
        stageRecorder.record(
            .rpmSourceViewConstruction,
            package: package.name,
            family: package.family,
            durationNanoseconds: elapsedNanoseconds(since: sourceViewStart),
            inputByteCount: sourceInputByteCount,
            outputByteCount: sourceViewByteCount)
        let spec = top.appending("SPECS/\(package.name.rawValue).spec")
        try context.files.write(Array(rpmSpec(package).utf8), to: spec)
        let rpmConfiguration = top.appending("rpmrc")
        try context.files.write(
            Array(
                "buildarch_compat: aarch64: \(package.architecture) noarch\n".utf8),
            to: rpmConfiguration)
        let rpmBuildStart = ContinuousClock().now
        try await requireSuccess(
            .named("rpmbuild"),
            [
                "-bb", "--target", package.architecture,
                "--rcfile", "/usr/lib/rpm/rpmrc:\(rpmConfiguration.string)",
                "--dbpath", top.appending("rpmdb").string,
                "--define", "_topdir \(top.string)",
                "--define", "_dbpath \(top.appending("rpmdb").string)",
                "--define", "_tmppath \(top.appending("tmp").string)",
                "--define", "_builddir \(top.appending("BUILD").string)",
                "--define", "_buildrootdir \(top.appending("BUILDROOT").string)",
                "--define", "_rpmdir \(top.appending("RPMS").string)",
                "--define", "_srcrpmdir \(top.appending("SRPMS").string)",
                "--define", "_binary_payload w7.zstdio",
                "--define", "_source_date_epoch \(rpmSourceDateEpoch)",
                "--define", "use_source_date_epoch_as_buildtime 1",
                "--define", "_build_mtime_policy clamp_to_source_date_epoch",
                spec.string,
            ],
            environment: reproducibleEnvironment.merging([
                "HOME": top.string,
                // RPM treats epoch zero as absent and falls back to the wall clock.
                "SOURCE_DATE_EPOCH": rpmSourceDateEpoch,
                "TMPDIR": top.appending("tmp").string,
            ]) { _, scoped in scoped },
            context: context)
        let built = top.appending(
            "RPMS/\(package.architecture)/\(nativeArchiveName(package))")
        let builtByteCount = try linuxNativePackageLogicalByteCount(
            at: built,
            files: context.files)
        stageRecorder.record(
            .rpmBuild,
            package: package.name,
            family: package.family,
            durationNanoseconds: elapsedNanoseconds(since: rpmBuildStart),
            inputByteCount: sourceViewByteCount,
            outputByteCount: builtByteCount)
        let archivePublicationStart = ContinuousClock().now
        try context.files.move(from: built, to: archive)
        stageRecorder.record(
            .rpmArchivePublication,
            package: package.name,
            family: package.family,
            durationNanoseconds: elapsedNanoseconds(since: archivePublicationStart),
            inputByteCount: builtByteCount,
            outputByteCount: builtByteCount)
        let cleanupInputByteCount = try linuxNativePackageLogicalByteCount(
            at: top,
            files: context.files)
        let cleanupStart = ContinuousClock().now
        try context.files.remove(top)
        stageRecorder.record(
            .rpmCleanup,
            package: package.name,
            family: package.family,
            durationNanoseconds: elapsedNanoseconds(since: cleanupStart),
            inputByteCount: cleanupInputByteCount,
            outputByteCount: 0)
    }
}

package func rpmSpec(_ package: LinuxNativePackageManifest) -> String {
    let versionParts = package.version.split(separator: "-", maxSplits: 1)
    let version = String(versionParts[0])
    let release = versionParts.count == 2 ? String(versionParts[1]) : "1"
    var headers = [
        "Name: \(package.name.rawValue)",
        "Version: \(version)",
        "Release: \(release)",
        "Summary: \(package.summary)",
        "License: Apache-2.0",
        "BuildArch: \(package.architecture)",
    ]
    headers += relationshipStrings(package).map { "Requires: \($0)" }
    headers += package.conflicts.map { "Conflicts: \($0)" }
    let files = package.ownedPaths.map { path in
        var directives: [String] = []
        if path.configurationFile {
            directives.append("%config(noreplace)")
        }
        if let permissions = path.permissions {
            let digits = String(permissions, radix: 8)
            let mode = String(repeating: "0", count: max(0, 4 - digits.count)) + digits
            directives.append("%attr(\(mode),root,root)")
        }
        directives.append(path.path)
        return directives.joined(separator: " ")
    }
    return
        "%global __os_install_post %{nil}\n"
        + headers.joined(separator: "\n")
        + "\n\n%description\n\(package.summary)\n"
        + "\n%prep\n%build\n%install\n"
        + "cp -a %{_sourcedir}/root/. %{buildroot}/\n"
        + "\n%files\n%defattr(-,root,root,-)\n"
        + files.joined(separator: "\n") + "\n"
}

func parseRPMArchiveEntry(
    _ raw: String
) throws -> LinuxNativePackageArchiveEntry? {
    let fields = raw.split(
        maxSplits: 10,
        omittingEmptySubsequences: true,
        whereSeparator: { $0.isWhitespace })
    guard fields.count == 11, fields[0].hasPrefix("/"),
        let rawMode = UInt16(fields[4], radix: 8)
    else { return nil }
    let kind: LinuxNativePackagePathKind
    switch rawMode & 0o170000 {
    case 0o100000: kind = .file
    case 0o040000: kind = .tree
    case 0o120000: kind = .symbolicLink
    default: return nil
    }
    return LinuxNativePackageArchiveEntry(
        path: String(fields[0]),
        kind: kind,
        permissions: rawMode & 0o7777,
        rootOwned: fields[5] == "root" && fields[6] == "root",
        symbolicLinkTarget: kind == .symbolicLink ? String(fields[10]) : nil,
        configurationFile: fields[7] == "1",
        raw: raw)
}
