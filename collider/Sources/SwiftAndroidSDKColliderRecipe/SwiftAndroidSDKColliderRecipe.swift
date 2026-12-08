import ColliderCore
import Foundation
import SystemPackage

/// swift.org's Android Swift SDK, installed on the linux-x86_64 role.
///
/// The Linux role compiles Android with the host's swift.org toolchain, which
/// is the toolchain this SDK is released against, so the SDK needs no
/// assembly: the pinned bundle is downloaded, unpacked, and linked to the
/// Android NDK by the bundle's own setup script. Other roles fetch the
/// installed bundle as a task product.
public enum SwiftAndroidSDKColliderRecipe {
    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "swift-android-sdk"),
        canonicalName: "swift-android-sdk",
        directoryName: "swift-sdk")

    package enum TaskIDs {
        package static let download = TaskID(rawValue: "swift-android-sdk.download")
        package static let install = TaskID(rawValue: "swift-android-sdk.install")
    }

    /// The installed SDK, as the Android build context names it.
    package struct Artifacts: Sendable {
        package let component: ComponentDefinition
        /// The directory holding the artifact bundle, which SwiftPM is told
        /// to search with `--swift-sdks-path`.
        package let sdkRoot: ArtifactReference
        package let bundleID: String
        package let snapshot: String
    }

    package static func prepare(
        inputsFile: FilePath,
        cacheRoot: FilePath,
        ndkRoot: FilePath
    ) throws -> Artifacts {
        let inputs = try SwiftAndroidSDKInputs.load(from: inputsFile)
        guard let digest = ArtifactDigest(sha256Hex: inputs.androidSDK.sha256) else {
            throw SwiftAndroidSDKFailure.invalid("androidSDK.sha256")
        }
        guard let url = URL(string: inputs.androidSDK.url), let host = url.host else {
            throw SwiftAndroidSDKFailure.invalid("androidSDK.url")
        }
        let archivePath = cacheRoot.appending(
            "downloads/\(inputs.bundleID).artifactbundle.tar.gz")
        let installRoot = cacheRoot.appending("installed/\(inputs.androidSDK.sha256.prefix(24))")
        let lock = TaskLock.checkout("swift-android-sdk")

        var download = TaskBuilder(id: TaskIDs.download, component: descriptor.id)
        let archive: ArtifactReference = try download.output(
            "archive", path: archivePath, validation: .regularFile)
        let downloadTask = download.build(
            locks: [lock],
            action: try AnyColliderAction(
                DownloadSwiftAndroidSDKAction(
                    specification: try DownloadSpec(
                        url: url,
                        permittedRedirectOrigins: ["https://\(host)"],
                        expectedDigest: digest,
                        maximumResponseSize: inputs.androidSDK.maximumResponseSize,
                        acceptedMediaTypes: [
                            "application/octet-stream", "application/gzip",
                            "application/x-gzip", "application/x-tar",
                        ],
                        requestTimeoutSeconds: 300,
                        inactivityTimeoutSeconds: 60,
                        maximumRedirects: 5,
                        maximumRetries: 2,
                        resumption: .validatorRequired),
                    destination: archivePath)))

        var install = TaskBuilder(id: TaskIDs.install, component: descriptor.id)
        install.consume(archive)
        let sdkRoot: ArtifactReference = try install.output(
            "sdk-root", path: installRoot, validation: .nonEmptyDirectory)
        let installTask = install.build(
            inputs: [
                .file(inputsFile),
                .file(ndkRoot.appending("source.properties")),
            ],
            locks: [lock],
            action: try AnyColliderAction(
                InstallSwiftAndroidSDKAction(
                    archive: archivePath,
                    destination: installRoot,
                    bundleID: inputs.bundleID,
                    ndkRoot: ndkRoot)))

        return Artifacts(
            component: try ComponentDefinition(
                descriptor: descriptor,
                tasks: [downloadTask, installTask],
                entrypoints: [],
                storage: [
                    StorageDeclaration(
                        id: "swift-android-sdk",
                        owner: descriptor.id,
                        producers: [.task(downloadTask.id), .task(installTask.id)],
                        storageClass: .cache,
                        root: cacheRoot,
                        safetyRoot: cacheRoot.removingLastComponent(),
                        retentionPolicy: .singleWorkingSet)
                ]),
            sdkRoot: sdkRoot,
            bundleID: inputs.bundleID,
            snapshot: inputs.snapshot)
    }
}

/// `swift-sdk/toolchain-inputs.json`: the swift.org release the Linux
/// role's toolchain is, and the Android SDK published with it.
package struct SwiftAndroidSDKInputs: Codable, Sendable {
    package struct Archive: Codable, Sendable {
        package let url: String
        package let sha256: String
        package let maximumResponseSize: Int64
    }

    package let snapshot: String
    package let androidSDK: Archive

    package var bundleID: String { "\(snapshot)_android" }

    package static func load(from path: FilePath) throws -> Self {
        try JSONDecoder().decode(
            Self.self, from: Data(contentsOf: URL(fileURLWithPath: path.string)))
    }
}

package enum SwiftAndroidSDKFailure: Error, CustomStringConvertible {
    case invalid(String)

    package var description: String {
        switch self {
        case .invalid(let field): "swift-sdk/toolchain-inputs.json: invalid \(field)"
        }
    }
}

struct DownloadSwiftAndroidSDKAction: ColliderAction {
    static let kind: ActionKind = "swift-android-sdk.download"

    let identity: DownloadActionIdentity

    init(specification: DownloadSpec, destination: FilePath) {
        identity = DownloadActionIdentity(specification: specification, destination: destination)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [ActionEffect(.readWrite, scope: .output(identity.destination))],
            networkAccess: .contentAddressed,
            executionPlatform: .linuxBuild)
    }

    func execute(in context: ActionContext) async throws {
        try await context.downloads.download(identity.specification, to: identity.destination)
    }

    func validateOutputs(using files: ActionFileSystem) throws {
        try identity.validateOutput(using: files)
    }
}

/// Unpacks the bundle into a candidate directory, links it to the NDK with
/// the bundle's own `setup-android-sdk.sh`, and moves the result into place,
/// so the destination is either the complete SDK or absent.
struct InstallSwiftAndroidSDKAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let archive: FilePath
        let destination: FilePath
        let bundleID: String
        let ndkRoot: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: archive)
            encoder.append(path: destination)
            encoder.append(bundleID)
            encoder.append(path: ndkRoot)
        }
    }

    static let kind: ActionKind = "swift-android-sdk.install"
    private static let tar = CommandSpec.Executable.path("/usr/bin/tar")

    let archive: FilePath
    let destination: FilePath
    let bundleID: String
    let ndkRoot: FilePath

    var identity: Identity {
        Identity(archive: archive, destination: destination, bundleID: bundleID, ndkRoot: ndkRoot)
    }

    private var candidate: FilePath {
        destination.removingLastComponent().appending(
            ".\(destination.lastComponent?.string ?? "sdk").candidate")
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [ActionToolRequirement("tar", executable: Self.tar, role: .semantic)],
            effects: [
                ActionEffect(.read, scope: .input(archive)),
                ActionEffect(.read, scope: .input(ndkRoot)),
                ActionEffect(.readWrite, scope: .output(destination)),
                ActionEffect(.readWrite, scope: .scratch(candidate)),
            ],
            executionPlatform: .linuxBuild)
    }

    func execute(in context: ActionContext) async throws {
        let files = context.files
        try files.remove(candidate)
        try files.createDirectory(candidate)
        defer { try? files.remove(candidate) }
        try await run(
            Self.tar, ["-xzf", archive.string, "-C", candidate.string],
            environment: [:], in: context)
        let setup = candidate.appending(
            "\(bundleID).artifactbundle/swift-android/scripts/setup-android-sdk.sh")
        try await run(
            .path(setup), [],
            environment: ["ANDROID_NDK_HOME": ndkRoot.string],
            in: context)
        try files.remove(destination)
        try files.move(from: candidate, to: destination)
    }

    private func run(
        _ executable: CommandSpec.Executable,
        _ arguments: [String],
        environment: [String: String],
        in context: ActionContext
    ) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: executable,
                arguments: arguments,
                workingDirectory: candidate,
                environment: environment,
                output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "installing the Swift Android SDK failed")
        }
    }
}
