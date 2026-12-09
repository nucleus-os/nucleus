import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

/// The newest libwayland release, built for one test lane.
///
/// Nucleus compiles against the distribution's libwayland (Ubuntu's 1.24) and
/// generates the core protocol from the newest `wayland.xml`, so a newer
/// libwayland unlocks the requests and events the build's headers lack. That
/// path only runs against a newer library: this build is loaded in place of
/// the distribution's by the Wayland loopback tests, so `get_release`, `warp`
/// and the other post-1.24 messages run in CI rather than only compiling.
/// Nothing ships or links it.
package struct CurrentLibwayland {
    package let tasks: [TaskDeclaration]
    package let prefix: ArtifactReference
    /// Where the archive and the installed prefix live, for the owning
    /// component's storage declaration.
    package let root: FilePath

    /// The directory a test process puts first on its library path.
    package var libraryDirectory: FilePath { prefix.path.appending("lib") }

    package static let version = "1.26.0"
    static let archiveSHA256 =
        "64176eaa46e4969903e286f8e5ef8331affc17fdf03ac9b58381d2b23162b7a3"

    package init(
        cacheRoot: FilePath,
        environment: [String: String],
        builder: LinuxHostConfiguration
    ) throws {
        let target = NativeLinuxTarget(architecture: .x86_64)
        let archiveName = "wayland-\(Self.version).tar.xz"
        guard let digest = ArtifactDigest(sha256Hex: Self.archiveSHA256),
            let url = URL(
                string:
                    "https://gitlab.freedesktop.org/wayland/wayland/-/releases/\(Self.version)/downloads/\(archiveName)"
            )
        else {
            preconditionFailure("the pinned libwayland release is invalid")
        }
        let download = try DownloadSpec(
            url: url,
            permittedRedirectOrigins: ["https://gitlab.freedesktop.org"],
            expectedDigest: digest,
            maximumResponseSize: 16 * 1_024 * 1_024,
            acceptedMediaTypes: ["application/octet-stream", "application/x-xz"])
        let root = cacheRoot.appending("inputs/wayland/libwayland-\(Self.version)")
        self.root = root
        let archive = root.appending(archiveName)

        var downloadBuilder = TaskBuilder(
            id: TaskID(rawValue: "linux.libwayland-current-download"),
            component: ComponentID(rawValue: "linux"))
        let downloaded: ArtifactReference = try downloadBuilder.output(
            "archive", path: archive, validation: .regularFile)
        let downloadTask = downloadBuilder.build(
            locks: [.checkout("libwayland-current")],
            action: try AnyColliderAction(
                DownloadLibwaylandAction(specification: download, destination: archive)))

        let prefixPath = root.appending("prefix")
        let workspace = builder.workspace(
            PersistentWorkspaceDeclaration(
                identity: PersistentWorkspaceIdentity(
                    key: "libwayland-current-intermediates",
                    artifactTarget: target.artifactTarget,
                    role: "build"),
                capacityBytes: 4 * 1_024 * 1_024 * 1_024))
        let work = workspace.directory
        let script = """
            set -eu
            rm -rf "\(work.string)/source" "\(work.string)/build"
            mkdir -p "\(work.string)/source"
            tar -xf "\(archive.string)" -C "\(work.string)/source" --strip-components=1
            meson setup "\(work.string)/build" "\(work.string)/source" \\
              --prefix="\(prefixPath.string)" --libdir=lib --buildtype=release \\
              -Dtests=false -Ddocumentation=false -Ddtd_validation=false -Dscanner=true
            meson compile -C "\(work.string)/build"
            meson install -C "\(work.string)/build" --no-rebuild
            """
        let command = LinuxCommand(
            artifactTarget: target.artifactTarget,
            environmentRecord: builder.environmentRecordPath,
            executable: .named("bash"),
            arguments: ["-c", script],
            workingDirectory: work,
            environment: builder.commandEnvironment(
                environment,
                adding: [
                    "CC": "/usr/bin/clang",
                    "PKG_CONFIG_LIBDIR":
                        "/usr/lib/\(target.gnuArchitecture)/pkgconfig:/usr/share/pkgconfig",
                ]),
            inputs: [archive],
            outputs: [prefixPath],
            workspaces: [workspace])

        var buildBuilder = TaskBuilder(
            id: TaskID(rawValue: "linux.libwayland-current"),
            component: ComponentID(rawValue: "linux"))
        buildBuilder.consume(downloaded)
        buildBuilder.consume(builder.environmentRecord)
        prefix = try buildBuilder.output(
            "prefix", path: prefixPath, validation: .nonEmptyDirectory)
        let buildTask = buildBuilder.build(
            inputs: [.string(name: "libwayland-version", value: Self.version)],
            locks: [.checkout("libwayland-current")],
            action: try AnyColliderAction(
                BuildLibwaylandAction(prefix: prefixPath, commands: [command])))
        tasks = [downloadTask, buildTask]
    }
}

struct DownloadLibwaylandAction: ColliderAction {
    static let kind: ActionKind = "linux.download-libwayland"

    let identity: DownloadActionIdentity

    init(specification: DownloadSpec, destination: FilePath) {
        identity = DownloadActionIdentity(
            specification: specification, destination: destination)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [ActionEffect(.readWrite, scope: .output(identity.destination))],
            networkAccess: .contentAddressed,
            executionPlatform: nil)
    }

    func execute(in context: ActionContext) async throws {
        try await context.downloads.download(identity.specification, to: identity.destination)
    }

    func validateOutputs(using files: ActionFileSystem) throws {
        try identity.validateOutput(using: files)
    }
}

struct BuildLibwaylandAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let prefix: FilePath
        let pipeline: LinuxCommandPipeline.Identity

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: prefix)
            encoder.append(nested: pipeline)
        }
    }

    static let kind: ActionKind = "linux.build-libwayland"

    let prefix: FilePath
    let pipeline: LinuxCommandPipeline

    init(prefix: FilePath, commands: [LinuxCommand]) throws {
        self.prefix = prefix
        pipeline = try LinuxCommandPipeline(commands)
    }

    var identity: Identity { Identity(prefix: prefix, pipeline: pipeline.identity) }

    var requirements: ActionRequirements {
        var effects = pipeline.requirements.effects
        let own = ActionEffect(.readWrite, scope: .output(prefix))
        if !effects.contains(own) { effects.append(own) }
        return ActionRequirements(
            effects: effects,
            persistentWorkspaceEffects: pipeline.requirements.persistentWorkspaceEffects,
            lane: pipeline.requirements.lane,
            networkAccess: pipeline.requirements.networkAccess,
            executionPlatform: pipeline.requirements.executionPlatform,
            artifactTarget: pipeline.requirements.artifactTarget)
    }

    func execute(in context: ActionContext) async throws {
        try context.files.remove(prefix)
        try context.files.createDirectory(prefix)
        try await pipeline.execute(in: context)
    }
}
