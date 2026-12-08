import ColliderCore
import Foundation
import SystemPackage

struct DownloadCEFAction: ColliderAction {
    static let kind: ActionKind = "cef.download"

    let identity: DownloadActionIdentity

    init(specification: DownloadSpec, destination: FilePath) {
        identity = DownloadActionIdentity(specification: specification, destination: destination)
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

/// Unpacks one official distribution on the host and checks that it is the
/// build the manifest pins. For macOS it also packages the distribution and
/// links an external consumer against it, because the host is that target.
struct UnpackCEFAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let distribution: CEFDistribution
        let target: CEFTarget
        let archive: FilePath
        let destination: FilePath
        let packagesForMacOS: Bool

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(distribution.cefVersion)
            encoder.append(distribution.cefCommit)
            encoder.append(distribution.chromiumCommit)
            encoder.append(distribution.target(target).sha256)
            encoder.append(target.rawValue)
            encoder.append(path: archive)
            encoder.append(path: destination)
            encoder.append(packagesForMacOS ? "package" : "unpack")
        }
    }

    static let kind: ActionKind = "cef.unpack"
    private static let tar = CommandSpec.Executable.path("/usr/bin/tar")
    private static let clang = CommandSpec.Executable.path("/usr/bin/clang")
    static let framework = "Chromium Embedded Framework.framework"

    let distribution: CEFDistribution
    let target: CEFTarget
    let archive: FilePath
    let destination: FilePath
    let packagesForMacOS: Bool

    var identity: Identity {
        Identity(
            distribution: distribution, target: target, archive: archive,
            destination: destination, packagesForMacOS: packagesForMacOS)
    }

    var requirements: ActionRequirements {
        var tools = [ActionToolRequirement("tar", executable: Self.tar, role: .semantic)]
        if packagesForMacOS {
            tools.append(ActionToolRequirement("clang", executable: Self.clang, role: .semantic))
        }
        return ActionRequirements(
            tools: tools,
            effects: [
                ActionEffect(.read, scope: .input(archive)),
                ActionEffect(.readWrite, scope: .output(destination)),
                ActionEffect(.readWrite, scope: .scratch(candidate)),
            ],
            // Each distribution unpacks on the role that builds for it.
            executionPlatform: packagesForMacOS ? .macOSARM64Native : .linuxBuild)
    }

    private var candidate: FilePath {
        destination.removingLastComponent().appending(".\(target.rawValue).candidate")
    }

    func execute(in context: ActionContext) async throws {
        let files = context.files
        try files.remove(candidate)
        try files.createDirectory(candidate)
        defer { try? files.remove(candidate) }
        try await run(
            Self.tar, ["-xjf", archive.string, "-C", candidate.string],
            in: candidate, context: context)
        let root = candidate.appending(distribution.directoryName(target))
        let readme = String(decoding: try files.read(root.appending("README.txt")), as: UTF8.self)
        for pin in [
            "CEF Version:      \(distribution.cefVersion)",
            "@\(distribution.cefCommit)",
            "Chromium Version: \(distribution.chromiumVersion)",
            "@\(distribution.chromiumCommit)",
        ] where !readme.contains(pin) {
            throw CEFActionFailure.invalid("\(target.rawValue) README does not state \(pin)")
        }
        if packagesForMacOS {
            try await packageMacOS(root, context: context)
        }
        try files.remove(destination)
        try files.move(from: root, to: destination)
    }

    /// Removes SwiftShader from the framework and links and runs a consumer
    /// from an application bundle's layout, which the framework's install name
    /// assumes.
    private func packageMacOS(_ root: FilePath, context: ActionContext) async throws {
        let files = context.files
        let libraries = root.appending("Release/\(Self.framework)/Libraries")
        for name in ["libvk_swiftshader.dylib", "vk_swiftshader_icd.json"] {
            guard try files.metadata(for: libraries.appending(name)) != nil else {
                throw CEFActionFailure.invalid("macOS framework has no \(name) to remove")
            }
            try files.remove(libraries.appending(name))
        }
        let consumer = candidate.appending("consumer")
        try files.createDirectory(consumer.appending("Contents/MacOS"))
        try files.createDirectory(consumer.appending("Contents/Frameworks"))
        try files.replaceSymlink(
            at: consumer.appending("Contents/Frameworks/\(Self.framework)"),
            target: root.appending("Release/\(Self.framework)").string)
        let source = consumer.appending("consumer.c")
        try files.write(
            Array(
                """
                #include "include/cef_version_info.h"
                int main(void) { return cef_version_info(0) == \(distribution.majorVersion) ? 0 : 1; }

                """.utf8),
            to: source)
        let executable = consumer.appending("Contents/MacOS/consumer")
        try await run(
            Self.clang,
            [
                "-I", root.string, source.string,
                "-F", root.appending("Release").string,
                "-framework", "Chromium Embedded Framework",
                "-o", executable.string,
            ],
            in: consumer, context: context)
        try await run(.path(executable), [], in: consumer, context: context)
        try files.remove(consumer)
    }

    private func run(
        _ executable: CommandSpec.Executable,
        _ arguments: [String],
        in directory: FilePath,
        context: ActionContext
    ) async throws {
        try context.cancellation.check()
        let result = try await context.commands.execute(
            CommandSpec(
                executable: executable, arguments: arguments,
                workingDirectory: directory, environment: [:], output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "CEF \(target.rawValue) packaging failed")
        }
    }
}

/// Packages one Linux distribution on the Linux role: SwiftShader removed,
/// `libcef.so` stripped and checked against the declared host libraries, and
/// an external consumer linked for the target.
struct PackageLinuxCEFAction: ColliderAction {
    static let kind: ActionKind = "cef.package-linux"

    let pipeline: LinuxCommandPipeline
    let destination: FilePath

    init(command: LinuxCommand, destination: FilePath) throws {
        pipeline = try LinuxCommandPipeline([command])
        self.destination = destination
    }

    var identity: LinuxCommandPipeline.Identity { pipeline.identity }
    var requirements: ActionRequirements { pipeline.requirements }

    func execute(in context: ActionContext) async throws {
        try context.files.createDirectory(destination)
        try await pipeline.execute(in: context)
    }
}

enum CEFActionFailure: Error, CustomStringConvertible {
    case invalid(String)

    var description: String {
        switch self {
        case .invalid(let message): message
        }
    }
}
