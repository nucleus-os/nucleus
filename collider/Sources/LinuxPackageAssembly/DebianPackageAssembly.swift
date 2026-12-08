import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageContracts
import SystemPackage

extension AssembleLinuxNativePackagesAction {
    static func assembleDebian(
        package: LinuxNativePackageManifest,
        root: FilePath,
        archive: FilePath,
        workRoot: FilePath,
        stageRecorder: LinuxNativePackageStageRecorder,
        context: ActionContext
    ) async throws {
        let payloadByteCount = try linuxNativePackageLogicalByteCount(
            at: root,
            files: context.files)
        let top = workRoot.appending("debian-\(package.name.rawValue)")
        let control = root.appending("DEBIAN")
        try context.files.remove(top)
        try context.files.createDirectory(top)
        let controlStart = ContinuousClock().now
        try context.files.createDirectory(control)
        try context.files.write(
            Array(debianControl(package).utf8),
            to: control.appending("control"))
        if !package.configurationFiles.isEmpty {
            try context.files.write(
                Array((package.configurationFiles.joined(separator: "\n") + "\n").utf8),
                to: control.appending("conffiles"))
        }
        let controlByteCount = try linuxNativePackageLogicalByteCount(
            at: control,
            files: context.files)
        stageRecorder.record(
            .debianControlTreeConstruction,
            package: package.name,
            family: package.family,
            durationNanoseconds: elapsedNanoseconds(since: controlStart),
            inputByteCount: payloadByteCount,
            outputByteCount: controlByteCount)
        let built = top.appending(nativeArchiveName(package))
        let buildStart = ContinuousClock().now
        try await requireSuccess(
            .named("dpkg-deb"),
            [
                "--root-owner-group",
                "--uniform-compression",
                "--compression=zstd",
                "--compression-level=7",
                "--threads-max=2",
                "--build",
                root.string,
                built.string,
            ],
            environment: reproducibleEnvironment,
            context: context)
        let builtByteCount = try linuxNativePackageLogicalByteCount(
            at: built,
            files: context.files)
        stageRecorder.record(
            .debianBuild,
            package: package.name,
            family: package.family,
            durationNanoseconds: elapsedNanoseconds(since: buildStart),
            inputByteCount: payloadByteCount + controlByteCount,
            outputByteCount: builtByteCount)
        let publicationStart = ContinuousClock().now
        try context.files.move(from: built, to: archive)
        stageRecorder.record(
            .debianArchivePublication,
            package: package.name,
            family: package.family,
            durationNanoseconds: elapsedNanoseconds(since: publicationStart),
            inputByteCount: builtByteCount,
            outputByteCount: builtByteCount)
        let cleanupStart = ContinuousClock().now
        try context.files.remove(control)
        try context.files.remove(top)
        stageRecorder.record(
            .debianCleanup,
            package: package.name,
            family: package.family,
            durationNanoseconds: elapsedNanoseconds(since: cleanupStart),
            inputByteCount: controlByteCount,
            outputByteCount: 0)
    }
}

package func debianControl(_ package: LinuxNativePackageManifest) -> String {
    var fields = [
        "Package: \(package.name.rawValue)",
        "Version: \(package.version)",
        "Architecture: \(package.architecture)",
        "Maintainer: Nucleus Project",
        "Section: misc",
        "Priority: optional",
    ]
    let dependencies = relationshipStrings(package)
    if !dependencies.isEmpty {
        fields.append("Depends: \(dependencies.joined(separator: ", "))")
    }
    if !package.conflicts.isEmpty {
        fields.append("Conflicts: \(package.conflicts.joined(separator: ", "))")
    }
    fields.append("Description: \(package.summary)")
    return fields.joined(separator: "\n") + "\n"
}
