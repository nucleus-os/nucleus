import ColliderCore
import Foundation
import SystemPackage

package enum SandboxTaskIDs {
    package static let dependencies = TaskID(rawValue: "sandbox.host-environment")
}

package struct SandboxArtifacts: Sendable {
    package let component: ComponentDefinition
    package let configuration: NativeSandboxBaseConfiguration
}

/// The Linux role's recorded host environment: the toolchain, packages, and
/// NDK every Linux task's identity names, and the compiler cache they share.
public enum SandboxColliderRecipe {
    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "sandbox"),
        canonicalName: "sandbox",
        directoryName: "collider/sandbox")

    package static func prepare(
        repositoryRoot: FilePath,
        cacheRoot: FilePath,
        workspaceRoot: FilePath,
        ccache: FilePath,
        environment: [String: String]
    ) throws -> SandboxArtifacts {
        let hostEnvironmentRecordPath = cacheRoot.appending("dependency-image-id")
        var dependencyBuilder = TaskBuilder(
            id: SandboxTaskIDs.dependencies,
            component: descriptor.id)
        let hostEnvironmentRecord: ArtifactReference =
            try dependencyBuilder.output(
                "image-id",
                path: hostEnvironmentRecordPath,
                validation: .regularFile)
        // Re-read on every run because installed packages change without any
        // input saying so.
        let packageList = repositoryRoot.appending("tools/linux-packages.txt")
        let dependencyTask = dependencyBuilder.build(
            inputs: [.file(packageList)],
            postconditions: [
                PathPostcondition(path: ccache, validation: .exists)
            ],
            locks: [.checkout("sandbox-host-environment")],
            assessmentPolicy: .always,
            action: try AnyColliderAction(
                RecordLinuxHostEnvironmentAction(
                    packageList: packageList,
                    swiftToolchain: NativeLinuxTarget.swiftToolchainRoot,
                    androidNDK: NativeLinuxTarget.androidNDKRoot,
                    record: cacheRoot.appending("host-environment"),
                    environmentRecord: hostEnvironmentRecordPath,
                    ccache: ccache)))
        let configuration = NativeSandboxBaseConfiguration(
            environmentRecord: hostEnvironmentRecord,
            ccache: ccache,
            workspaceRoot: workspaceRoot,
            environment: environment,
            androidNDKRoot: NativeLinuxTarget.androidNDKRoot.string)
        return SandboxArtifacts(
            component: try ComponentDefinition(
                descriptor: descriptor,
                tasks: [dependencyTask],
                entrypoints: [
                    ComponentEntrypoint(id: .bootstrap, roots: [dependencyTask.id])
                ],
                storage: [
                    StorageDeclaration(
                        id: "sandbox-metadata",
                        owner: descriptor.id,
                        producers: [.task(dependencyTask.id)],
                        storageClass: .cache,
                        root: cacheRoot,
                        safetyRoot: cacheRoot.removingLastComponent(),
                        retentionPolicy: .singleWorkingSet),
                    StorageDeclaration(
                        id: "sandbox-ccache",
                        owner: descriptor.id,
                        producers: [.task(dependencyTask.id)],
                        storageClass: .cache,
                        root: ccache,
                        safetyRoot: ccache.removingLastComponent(),
                        retentionPolicy: .toolManagedLimit(
                            maximumBytes: 50 * 1_024 * 1_024 * 1_024)),
                ]),
            configuration: configuration)
    }
}
