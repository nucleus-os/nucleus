import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

/// Skia for the SDK's Linux applications: a SwiftPM artifact bundle holding one
/// static library per architecture and the headers the SDK's bridges include,
/// zipped and checksummed the way SwiftPM verifies a remote binary target. It
/// is the Linux counterpart of the macOS XCFramework, built from the same Skia
/// archives the monorepo's Linux builds link.
struct LinuxSkiaSDKBundle {
    static let name = "NucleusSkiaLinux"
    static let directoryName = "\(name).artifactbundle"
    static let zipName = "\(directoryName).zip"

    /// A directory the SDK's bridges compile against: `path` beneath the Skia
    /// checkout or its materialized dependencies, which the bundle merges
    /// into one header tree.
    struct HeaderSearchRoot: Equatable, Sendable {
        enum Tree: Sendable {
            case checkout
            case dependencies
        }

        let tree: Tree
        let path: String

        /// The directory on the host, beneath the given trees.
        func directory(checkout: FilePath, dependencies: FilePath) -> String {
            let root = tree == .checkout ? checkout : dependencies
            return path.isEmpty ? root.string : root.appending(path).string
        }
    }

    /// Where the bridges' Skia includes resolve, in the monorepo's Linux search
    /// order: the two trees' roots, then the subtrees Skia's own sources search,
    /// its `src`, its vendored Vulkan headers, and Vulkan Memory Allocator's
    /// wrapper and header. One list drives both the discovery pass's search
    /// path and the bundle's `headerPaths`, so a consumer compiles the bridges
    /// against the directories their headers were found through.
    static let headerSearchRoots: [HeaderSearchRoot] = [
        HeaderSearchRoot(tree: .dependencies, path: ""),
        HeaderSearchRoot(tree: .checkout, path: ""),
        HeaderSearchRoot(tree: .checkout, path: "src"),
        HeaderSearchRoot(tree: .checkout, path: "include/third_party/vulkan"),
        HeaderSearchRoot(tree: .checkout, path: "src/gpu/vk/vulkanmemoryallocator"),
        HeaderSearchRoot(
            tree: .dependencies, path: "third_party/externals/vulkanmemoryallocator/include"),
        HeaderSearchRoot(
            tree: .dependencies, path: "third_party/externals/vulkan-headers/include"),
    ]

    /// The bundle's `headerPaths`: each search root within its merged header
    /// tree, once, in search order.
    static var headerPaths: [String] {
        headerSearchRoots.map { $0.path.isEmpty ? "include" : "include/\($0.path)" }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    let tasks: [TaskDeclaration]
    let bundle: ArtifactReference
    let zip: ArtifactReference
    let checksum: ArtifactReference

    /// - Parameters:
    ///   - skia: each Linux target's exported Skia archives.
    ///   - headerRoots: the Skia checkout and its materialized dependencies,
    ///     the roots the bundle's header paths are relative to.
    ///   - bridgeSources: the SDK's C++ sources that include Skia, each beside
    ///     its own `include/` tree.
    init(
        component: ComponentID,
        root: FilePath,
        skia: [NativeLinuxTarget: ArtifactReference],
        externalSources: ArtifactReference,
        headerRoots: (checkout: FilePath, dependencies: FilePath),
        bridgeSources: [FilePath],
        builder: LinuxHostConfiguration,
        lock: TaskLock
    ) throws {
        var tasks: [TaskDeclaration] = []
        var libraries: [(target: NativeLinuxTarget, library: ArtifactReference)] = []
        for (target, archives) in skia.sorted(by: { $0.key.identifier < $1.key.identifier }) {
            let export = root.appending("skia-\(target.identifier)")
            var task = TaskBuilder(
                id: TaskID(rawValue: "sdk.skia-library.\(target.identifier)"), component: component)
            task.consume(archives)
            task.consume(builder.environmentRecord)
            let library: ArtifactReference = try task.output(
                "library", path: export.appending("libNucleusSkia.a"), validation: .regularFile)
            // llvm-ar writes the symbol index for any ELF target.
            let command = Self.command(
                script: #"build="$1"; export="$2"; shift 2; "#
                    + #"find "$export" -mindepth 1 -maxdepth 1 -exec rm -rf {} +; "#
                    + #"{ echo "create $export/libNucleusSkia.a"; "#
                    + #"for archive; do echo "addlib $build/$archive"; done; "#
                    + #"echo save; echo end; } | llvm-ar -M"#,
                name: "skia-sdk-library",
                arguments: [archives.path.string, export.string] + requiredArchives,
                workingDirectory: export,
                inputs: [archives.path],
                output: export,
                builder: builder)
            tasks.append(
                task.build(
                    locks: [lock],
                    action: try AnyColliderAction(
                        RunSkiaBuildAction(commands: [command], exportDirectory: export))))
            libraries.append((target, library))
        }

        let headersExport = root.appending("skia-headers")
        var headersTask = TaskBuilder(
            id: TaskID(rawValue: "sdk.skia-headers.linux"), component: component)
        headersTask.consume(externalSources)
        headersTask.consume(builder.environmentRecord)
        let headers: ArtifactReference = try headersTask.output(
            "headers", path: headersExport, validation: .nonEmptyDirectory)
        let bridgeDirectories = bridgeSources.map { $0.removingLastComponent() }
            .reduce(into: [FilePath]()) { if !$0.contains($1) { $0.append($1) } }
        // The headers the bridges include, found by the compiler rather than
        // listed, copied under their path relative to the Skia checkout, its
        // dependencies, or the toolchain's include directory: the bridges'
        // Swift import annotations come from the toolchain's <swift/bridging>,
        // which a stock Linux toolchain's clang does not search.
        let swiftToolchain = NativeLinuxTarget.swiftToolchainRoot.string
        let headersCommand = Self.command(
            script: ##"""
                skia="$1"; deps="$2"; export="$3"; swift="$4"; shift 4
                search=()
                while [ "$1" != "--" ]; do search+=(-I "$1"); shift; done
                shift
                find "$export" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
                dependencies="$(mktemp)"
                trap 'rm -f "$dependencies"' EXIT
                for bridge; do
                  clang++ -std=c++20 -DSK_GRAPHITE -DSK_VULKAN -DNDEBUG \
                    -DSK_GAMMA_APPLY_TO_A8 -DSK_ALLOW_STATIC_GLOBAL_INITIALIZERS=1 \
                    -MM -MT bridge -MF "$dependencies" \
                    -I "$(dirname "$bridge")/include" -I "$swift/usr/include" \
                    "${search[@]}" "$bridge"
                  sed -e 's/^bridge://' -e 's/\\$//' "$dependencies" | tr ' ' '\n' |
                    while read -r header; do
                      case "$header" in
                        "$skia"/*) relative="${header#"$skia"/}" ;;
                        "$deps"/*) relative="${header#"$deps"/}" ;;
                        "$swift"/usr/include/*) relative="${header#"$swift"/usr/include/}" ;;
                        *) continue ;;
                      esac
                      install -D --mode=0644 "$header" "$export/$relative"
                    done
                done
                """##,
            name: "skia-sdk-headers",
            arguments: [
                headerRoots.checkout.string, headerRoots.dependencies.string,
                headersExport.string, swiftToolchain,
            ]
                + Self.headerSearchRoots.map {
                    $0.directory(
                        checkout: headerRoots.checkout,
                        dependencies: headerRoots.dependencies)
                } + ["--"] + bridgeSources.map(\.string),
            workingDirectory: headersExport,
            inputs: [headerRoots.checkout, headerRoots.dependencies] + bridgeDirectories,
            output: headersExport,
            builder: builder)
        tasks.append(
            headersTask.build(
                inputs: ([headerRoots.checkout] + bridgeDirectories).map { .sourceCheckout($0) },
                locks: [lock],
                action: try AnyColliderAction(
                    RunSkiaBuildAction(
                        commands: [headersCommand], exportDirectory: headersExport))))

        var assembly = TaskBuilder(
            id: TaskID(rawValue: "sdk.skia-bundle.linux"), component: component)
        assembly.consume(headers)
        for (_, library) in libraries { assembly.consume(library) }
        let bundlePath = root.appending(Self.directoryName)
        let zipPath = root.appending(Self.zipName)
        let checksumPath = root.appending("\(Self.zipName).sha256")
        bundle = try assembly.output("bundle", path: bundlePath, validation: .nonEmptyDirectory)
        zip = try assembly.output("zip", path: zipPath, validation: .regularFile)
        checksum = try assembly.output("checksum", path: checksumPath, validation: .regularFile)
        tasks.append(
            assembly.build(
                locks: [lock],
                action: try AnyColliderAction(
                    AssembleLinuxSkiaBundleAction(
                        headers: headers.path,
                        libraries: libraries.map {
                            AssembleLinuxSkiaBundleAction.Library(
                                triple: $0.target.targetTriple, path: $0.library.path)
                        },
                        bundle: bundlePath, zip: zipPath, checksum: checksumPath))))
        self.tasks = tasks
    }

    /// A bash script run with its arguments.
    private static func command(
        script: String,
        name: String,
        arguments: [String],
        workingDirectory: FilePath,
        inputs: [FilePath],
        output: FilePath,
        builder: LinuxHostConfiguration
    ) -> LinuxCommand {
        LinuxCommand(
            artifactTarget: .linuxBuild,
            environmentRecord: builder.environmentRecordPath,
            executable: .named("bash"),
            arguments: ["-euc", script, name] + arguments,
            workingDirectory: workingDirectory,
            environment: builder.commandEnvironment(builder.base.environment),
            inputs: inputs,
            outputs: [output])
    }
}

/// Lays out the Linux Skia artifact bundle: the shared headers at `include/`,
/// each architecture's library under its triple, and the `info.json` SwiftPM
/// reads, then zips it and records the zip's SHA-256.
struct AssembleLinuxSkiaBundleAction: ColliderAction, ColliderActionIdentity {
    struct Library: Hashable, Sendable {
        let triple: String
        let path: FilePath
    }

    static let kind: ActionKind = "core.assemble-linux-skia-bundle"
    /// It packages Linux libraries, so the Linux role assembles it, with the
    /// declared `zip` package.
    private static let zipTool = CommandSpec.Executable.path("/usr/bin/zip")

    let headers: FilePath
    let libraries: [Library]
    let bundle: FilePath
    let zip: FilePath
    let checksum: FilePath

    var identity: Self { self }

    func encode(into encoder: inout IdentityEncoder) {
        encoder.append(path: headers)
        encoder.appendSequence(libraries) { encoder, library in
            encoder.append(library.triple)
            encoder.append(path: library.path)
        }
        encoder.append(path: bundle)
        encoder.append(path: zip)
        encoder.append(path: checksum)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [ActionToolRequirement("zip", executable: Self.zipTool, role: .semantic)],
            effects: [ActionEffect(.read, scope: .input(headers))]
                + libraries.map { ActionEffect(.read, scope: .input($0.path)) } + [
                    ActionEffect(.readWrite, scope: .output(bundle)),
                    ActionEffect(.readWrite, scope: .output(zip)),
                    ActionEffect(.readWrite, scope: .output(checksum)),
                ],
            executionPlatform: .linuxBuild,
            artifactTarget: .linuxBuild)
    }

    /// The `info.json` of a bundle holding these libraries, whose headers are
    /// found through `headerPaths`.
    static func info(triples: [String], headerPaths: [String]) throws -> [UInt8] {
        struct Info: Encodable {
            struct Artifact: Encodable {
                let type = "staticLibrary"
                let version = "1"
                let variants: [Variant]
            }
            struct Variant: Encodable {
                struct Metadata: Encodable { let headerPaths: [String] }
                let path: String
                let supportedTriples: [String]
                let staticLibraryMetadata: Metadata
            }
            let schemaVersion = "1.0"
            let artifacts: [String: Artifact]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return Array(
            try encoder.encode(
                Info(artifacts: [
                    LinuxSkiaSDKBundle.name: Info.Artifact(
                        variants: triples.map {
                            Info.Variant(
                                path: "\($0)/libNucleusSkia.a", supportedTriples: [$0],
                                staticLibraryMetadata: .init(headerPaths: headerPaths))
                        })
                ]))) + Array("\n".utf8)
    }

    func execute(in context: ActionContext) async throws {
        for path in [bundle, zip, checksum]
        where try context.files.metadataWithoutFollowingSymlinks(for: path) != nil {
            try context.files.remove(path)
        }
        try context.files.copyTree(from: headers, to: bundle.appending("include"))
        for library in libraries {
            let directory = bundle.appending(library.triple)
            try context.files.createDirectory(directory)
            try context.files.copy(
                from: library.path, to: directory.appending("libNucleusSkia.a"))
        }
        // A search root no bridge header resolved through holds nothing to
        // search.
        var headerPaths: [String] = []
        for path in LinuxSkiaSDKBundle.headerPaths
        where try context.files.metadataWithoutFollowingSymlinks(for: bundle.appending(path))
            != nil
        {
            headerPaths.append(path)
        }
        try context.files.write(
            try Self.info(triples: libraries.map(\.triple), headerPaths: headerPaths),
            to: bundle.appending("info.json"))
        let result = try await context.commands.execute(
            CommandSpec(
                executable: Self.zipTool,
                // `-X` leaves out owner and extended timestamps; the archive
                // holds the bundle directory itself, as SwiftPM expects.
                arguments: ["-q", "-r", "-X", zip.string, bundle.lastComponent?.string ?? ""],
                workingDirectory: bundle.removingLastComponent(),
                environment: [:],
                output: .combined(limit: 65_536)))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Linux Skia artifact bundle ZIP assembly failed")
        }
        let digest = try context.files.digest(file: zip)
        try context.files.write(Array((digest.hexadecimal + "\n").utf8), to: checksum)
    }
}
