import ColliderCore
import SystemPackage

func fixtureMountedEntrypoint(
    environmentRecord: FilePath,
    role: String
) throws -> SandboxMountedEntrypoint {
    var builder = TaskBuilder(
        id: TaskID(rawValue: "fixture.\(role)-image"),
        component: ComponentID(rawValue: "fixture"))
    let environmentRecord = try builder.output(
        "image-id",
        path: environmentRecord,
        validation: .regularFile)
    return fixtureMountedEntrypoint(environmentRecord: environmentRecord, role: role)
}

func fixtureMountedEntrypoint(
    environmentRecord: ArtifactReference,
    role: String
) -> SandboxMountedEntrypoint {
    SandboxMountedEntrypoint(
        environmentRecord: environmentRecord,
        executable: FilePath("/bin/sh"),
        sandboxDirectory: "/collider-entrypoints/\(role)")
}
