import ColliderCore
import SystemPackage

struct AssembleMacOSSkiaArchiveAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let source: FilePath
        let destination: FilePath
        let framework: FilePath
        let zip: FilePath
        let checksum: FilePath
        let headerRoots: [FilePath]
        let bridgeSources: [FilePath]
        let archives: [String]

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: source)
            encoder.append(path: destination)
            encoder.append(path: framework)
            encoder.append(path: zip)
            encoder.append(path: checksum)
            encoder.appendSequence(headerRoots) { $0.append(path: $1) }
            encoder.appendSequence(bridgeSources) { $0.append(path: $1) }
            encoder.appendSequence(archives) { $0.append($1) }
        }
    }

    static let kind: ActionKind = "core.assemble-macos-skia-archive"
    private static let libtool = CommandSpec.Executable.path("/usr/bin/libtool")

    private static let xcrun = CommandSpec.Executable.path("/usr/bin/xcrun")
    private static let ditto = CommandSpec.Executable.path("/usr/bin/ditto")
    private static let xcodebuild = CommandSpec.Executable.path("/usr/bin/xcodebuild")

    let source: FilePath
    let destination: FilePath
    let framework: FilePath
    let zip: FilePath
    let checksum: FilePath
    let headerRoots: [FilePath]
    let bridgeSources: [FilePath]
    let archives: [String]

    var identity: Identity {
        Identity(
            source: source, destination: destination, framework: framework, zip: zip,
            checksum: checksum, headerRoots: headerRoots, bridgeSources: bridgeSources,
            archives: archives)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement("libtool", executable: Self.libtool, role: .semantic),
                ActionToolRequirement("xcrun", executable: Self.xcrun, role: .semantic),
                ActionToolRequirement("ditto", executable: Self.ditto, role: .semantic),
                ActionToolRequirement("xcodebuild", executable: Self.xcodebuild, role: .semantic),
            ],
            // Several bridge sources share a directory, and each source reads
            // the headers beside it, so the directory is declared once.
            effects: (headerRoots + bridgeSources.map { $0.removingLastComponent() })
                .reduce(into: [FilePath]()) { roots, root in
                    if !roots.contains(root) { roots.append(root) }
                }
                .map { ActionEffect(.read, scope: .input($0)) } + [
                    ActionEffect(.read, scope: .input(source)),
                    ActionEffect(.readWrite, scope: .output(destination.removingLastComponent())),
                ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        let directory = destination.removingLastComponent()
        try context.files.createDirectory(directory)
        let result = try await context.commands.execute(
            CommandSpec(
                executable: Self.libtool,
                arguments: ["-static", "-o", destination.string]
                    + archives.map { source.appending($0).string },
                workingDirectory: directory,
                environment: [:],
                output: .combined(limit: 65_536)))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Skia SDK archive assembly failed")
        }

        if try context.files.metadataWithoutFollowingSymlinks(for: framework) != nil {
            try context.files.remove(framework)
        }
        let headers = directory.appending("skia-export-headers")
        if try context.files.metadataWithoutFollowingSymlinks(for: headers) != nil {
            try context.files.remove(headers)
        }
        try context.files.createDirectory(headers)
        try await collectHeaders(in: headers, context: context)
        let frameworkResult = try await context.commands.execute(
            CommandSpec(
                executable: Self.xcodebuild,
                arguments: [
                    "-create-xcframework", "-library", destination.string, "-headers",
                    headers.string, "-output", framework.string,
                ],
                workingDirectory: directory,
                environment: [:],
                output: .combined(limit: 65_536)))
        guard frameworkResult.succeeded else {
            throw frameworkResult.executionFailure(reason: "Skia XCFramework assembly failed")
        }

        try context.files.remove(headers)

        if try context.files.metadataWithoutFollowingSymlinks(for: zip) != nil {
            try context.files.remove(zip)
        }
        let zipResult = try await context.commands.execute(
            CommandSpec(
                executable: Self.ditto,
                arguments: ["-c", "-k", "--keepParent", framework.string, zip.string],
                workingDirectory: directory,
                environment: [:],
                output: .combined(limit: 65_536)))
        guard zipResult.succeeded else {
            throw zipResult.executionFailure(reason: "Skia XCFramework ZIP assembly failed")
        }
        let digest = try context.files.digest(file: zip)
        try context.files.write(Array((digest.hexadecimal + "\n").utf8), to: checksum)
    }
    private func collectHeaders(in headers: FilePath, context: ActionContext) async throws {
        let depfile = headers.appending("bridge.d")
        var copied: Set<FilePath> = []
        for bridge in bridgeSources {
            let includes = [bridge.removingLastComponent().appending("include")] + headerRoots
            let result = try await context.commands.execute(
                CommandSpec(
                    executable: Self.xcrun,
                    arguments: [
                        "--sdk", "macosx", "clang++", "-std=c++20", "-DSK_GRAPHITE", "-DSK_METAL",
                        "-DNDEBUG", "-DSK_GAMMA_APPLY_TO_A8",
                        "-DSK_ALLOW_STATIC_GLOBAL_INITIALIZERS=1",
                        "-MM", "-MT", "bridge", "-MF", depfile.string,
                    ] + includes.flatMap { ["-I", $0.string] } + [bridge.string],
                    workingDirectory: headers,
                    environment: [:],
                    output: .combined(limit: 65_536)))
            guard result.succeeded else {
                throw result.executionFailure(reason: "Skia header discovery failed")
            }
            let dependencies = String(decoding: try context.files.read(depfile), as: UTF8.self)
            for path in Self.dependencyPaths(dependencies) {
                guard let root = headerRoots.first(where: { path.hasPrefix($0.string + "/") })
                else { continue }
                let relative = String(path.dropFirst(root.string.count + 1))
                let destination = headers.appending(relative)
                guard copied.insert(destination).inserted else { continue }
                try context.files.createDirectory(destination.removingLastComponent())
                try context.files.copy(from: FilePath(path), to: destination)
            }
        }
        try context.files.remove(depfile)
    }

    private static func dependencyPaths(_ depfile: String) -> [String] {
        var paths: [String] = []
        var path = ""
        var escaped = false
        for character in depfile.dropFirst("bridge:".count) {
            if escaped {
                if character != "\n" { path.append(character) }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character.isWhitespace {
                if !path.isEmpty { paths.append(path) }
                path = ""
            } else {
                path.append(character)
            }
        }
        if !path.isEmpty { paths.append(path) }
        return paths
    }

}
