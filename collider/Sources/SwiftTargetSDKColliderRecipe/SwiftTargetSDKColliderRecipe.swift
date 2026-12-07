import ColliderCore
#if os(macOS)
import ContainerizationArchive
#endif
import Foundation
import NativeBuilderColliderRecipe
import SystemPackage

public struct SwiftTargetSDKStoragePaths: Equatable, Sendable {
    public let cacheRoot: FilePath
    public let artifactRoot: FilePath
    public let downloadRoot: FilePath
    public let rebuildLock: FilePath

    public init(cacheRoot: FilePath, hostBuildRoot: FilePath) {
        self.cacheRoot = cacheRoot
        artifactRoot = cacheRoot.appending("swift-target-sdks")
        downloadRoot = cacheRoot.appending("downloads/swift-target-sdks")
        rebuildLock = hostBuildRoot.appending(
            "state/locks/swift-target-sdk-rebuild.lock")
    }
}

public struct SwiftTargetSDKInputs: Codable, Equatable, Sendable {
    public enum LinuxArchitecture: String, Codable, CaseIterable, Hashable, Sendable {
        case arm64
        case amd64 = "x86_64"

        public var triple: String {
            switch self {
            case .arm64: "aarch64-unknown-linux-gnu"
            case .amd64: "x86_64-unknown-linux-gnu"
            }
        }

        public var swiftBuildArchitecture: String {
            switch self {
            case .arm64: "aarch64"
            case .amd64: "x86_64"
            }
        }

        public var debianArchitecture: String {
            switch self {
            case .arm64: "arm64"
            case .amd64: "amd64"
            }
        }

        public var gnuArchitecture: String {
            switch self {
            case .arm64: "aarch64-linux-gnu"
            case .amd64: "x86_64-linux-gnu"
            }
        }

        public var artifactTarget: ArtifactTarget {
            switch self {
            case .arm64: .linuxARM64
            case .amd64: .linuxX86_64
            }
        }
    }

    public struct Input: Codable, Equatable, Sendable {
        public let maximumResponseSize: Int64
        public let sha256: String
        public let url: String

        public init(maximumResponseSize: Int64, sha256: String, url: String) {
            self.maximumResponseSize = maximumResponseSize
            self.sha256 = sha256
            self.url = url
        }
    }

    /// One Ubuntu package, named by where it sits in the archive pool rather
    /// than by a URL.
    ///
    /// A pool path holds exactly the current version of a package and loses the
    /// file when a new one publishes, so every package resolves through a
    /// snapshot timestamp instead. That timestamp is one decision about which
    /// archive this SDK is built from, and repeating it in 208 URLs made it 208
    /// decisions that could disagree -- which is what the builder image already
    /// did, installing from two snapshots at once. The package states the part
    /// that is its own and the inputs state the part they share.
    public struct UbuntuPackage: Codable, Equatable, Sendable {
        /// The package's location under the archive root, `pool/...`.
        public let path: String
        public let sha256: String

        public init(path: String, sha256: String) {
            self.path = path
            self.sha256 = sha256
        }

        public var fileName: String {
            String(path.split(separator: "/").last ?? "")
        }
    }

    /// One Linux target: the official swift.org toolchain whose runtime the
    /// SDK carries, and the Ubuntu packages its sysroot is assembled from.
    public struct LinuxTarget: Codable, Equatable, Sendable {
        public let architecture: LinuxArchitecture
        public let swiftToolchain: Input
        public let ubuntuPackages: [UbuntuPackage]

        public init(
            architecture: LinuxArchitecture,
            swiftToolchain: Input,
            ubuntuPackages: [UbuntuPackage]
        ) {
            self.architecture = architecture
            self.swiftToolchain = swiftToolchain
            self.ubuntuPackages = ubuntuPackages
        }
    }

    public struct Artifacts: Codable, Equatable, Sendable {
        public let androidSDK: Input
        public let macOSHostPackage: Input
    }

    public let artifacts: Artifacts
    public let linuxTargets: [LinuxTarget]
    public let snapshot: String
    /// The `snapshot.ubuntu.com` timestamp every Ubuntu package resolves
    /// through.
    public let ubuntuSnapshot: String

    /// Where a package is fetched from, for this snapshot.
    public func url(for package: UbuntuPackage) -> String {
        "https://snapshot.ubuntu.com/ubuntu/\(ubuntuSnapshot)/\(package.path)"
    }

    public var androidBundleID: String { "\(snapshot)_android" }
    public var linuxBundleID: String { "nucleus-swift-6.4-linux" }

    public static func load(from path: FilePath) throws -> Self {
        let data = try Data(contentsOf: URL(fileURLWithPath: path.string))
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

public struct SwiftLinuxTargetBuildConfiguration: Sendable {
    public let target: SwiftTargetSDKInputs.LinuxTarget
    /// Where the runtime half of the target's official toolchain is unpacked.
    public let toolchain: FilePath

    public init(
        target: SwiftTargetSDKInputs.LinuxTarget,
        toolchain: FilePath
    ) {
        self.target = target
        self.toolchain = toolchain
    }
}

public struct SwiftTargetSDKGenerationConfiguration: RecipeConfiguration {
    public let inputs: SwiftTargetSDKInputs
    public let inputsFile: FilePath
    public let androidAPILevel: UInt32
    public let downloadRoot: FilePath
    public let linuxTargets: [SwiftLinuxTargetBuildConfiguration]
    public let pkgConfigDirectory: FilePath
    public let candidate: FilePath
    public let generation: FilePath
    public let active: FilePath
    /// Where the native-sysroot facet is published, named by a digest over
    /// what determines the native half alone.
    public let nativeSysroot: FilePath
    public let ndkRoot: FilePath
    public let validationFixture: FilePath
    public let swiftExecutable: FilePath
    public let sdkDiscoveryRoot: FilePath
    public let displacedRoot: FilePath
    public let environment: [String: String]

    public init(
        inputs: SwiftTargetSDKInputs,
        inputsFile: FilePath,
        androidAPILevel: UInt32,
        downloadRoot: FilePath,
        linuxTargets: [SwiftLinuxTargetBuildConfiguration],
        pkgConfigDirectory: FilePath,
        candidate: FilePath,
        generation: FilePath,
        active: FilePath,
        nativeSysroot: FilePath,
        ndkRoot: FilePath,
        validationFixture: FilePath,
        swiftExecutable: FilePath,
        sdkDiscoveryRoot: FilePath,
        displacedRoot: FilePath,
        environment: [String: String]
    ) {
        self.inputs = inputs
        self.inputsFile = inputsFile
        self.androidAPILevel = androidAPILevel
        self.downloadRoot = downloadRoot
        self.linuxTargets = linuxTargets
        self.pkgConfigDirectory = pkgConfigDirectory
        self.candidate = candidate
        self.generation = generation
        self.active = active
        self.nativeSysroot = nativeSysroot
        self.ndkRoot = ndkRoot
        self.validationFixture = validationFixture
        self.swiftExecutable = swiftExecutable
        self.sdkDiscoveryRoot = sdkDiscoveryRoot
        self.displacedRoot = displacedRoot
        self.environment = environment
    }
}

public struct SwiftTargetSDKTaskSet: Sendable {
    public let tasks: [TaskDeclaration]
    public let selected: [TaskID]
    public let activeSDK: ArtifactReference
    public let activeSwift: ExecutableReference
    public let nativeSysroot: ArtifactReference
}

public enum SwiftTargetSDKRecipeFailure: Error, CustomStringConvertible, Sendable {
    case invalidInput(String)

    public var description: String {
        switch self {
        case .invalidInput(let message): message
        }
    }
}

public enum SwiftTargetSDKColliderRecipe: ColliderComponent {
    package struct PreparedComponent: Sendable {
        package let component: ComponentDefinition
        package let activeSDK: ArtifactReference
        package let activeSwift: ExecutableReference
        package let nativeSysroot: ArtifactReference
    }

    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "swift-sdk"),
        canonicalName: "swift-sdk",
        directoryName: "swift-sdk")
    private static let component = descriptor.id

    /// The files assembly writes into the Linux bundle from Collider's own
    /// definitions rather than from a download: its manifest, its Swift SDK
    /// metadata, and its toolset. A generation's identity covers them, so a
    /// change to any of them assembles a new generation.
    package static func assembledLinuxBundleFiles(
        _ inputs: SwiftTargetSDKInputs
    ) throws -> [[UInt8]] {
        [
            try linuxArtifactBundleManifest(inputs),
            try linuxSwiftSDKMetadata(inputs),
            AssembleSwiftTargetSDKsAction.linuxToolset,
        ]
    }

    public static func makeComponent(
        in context: RecipeContext
    ) throws -> ComponentDefinition {
        try prepare(in: context).component
    }

    package static func prepare(
        in context: RecipeContext
    ) throws -> PreparedComponent {
        let configuration: SwiftTargetSDKGenerationConfiguration =
            try context.configuration(for: descriptor.id)
        return try prepare(configuration)
    }

    package static func prepare(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        reuseActiveGeneration: Bool = true
    ) throws -> PreparedComponent {
        if reuseActiveGeneration,
            activeGenerationIsReusable(configuration)
        {
            return try reusableActiveGeneration(configuration)
        }
        let taskSet = try generation(configuration)
        let component = try ComponentDefinition(
            descriptor: descriptor,
            tasks: taskSet.tasks,
            entrypoints: [
                ComponentEntrypoint(
                    id: .build,
                    roots: Set(taskSet.selected))
            ],
            storage: storage(configuration, tasks: taskSet.tasks))
        return PreparedComponent(
            component: component,
            activeSDK: taskSet.activeSDK,
            activeSwift: taskSet.activeSwift,
            nativeSysroot: taskSet.nativeSysroot)
    }

    package static func activeGenerationIsReusable(
        _ configuration: SwiftTargetSDKGenerationConfiguration
    ) -> Bool {
        let activeURL = URL(fileURLWithPath: configuration.active.string)
        let resolvedActive = activeURL.resolvingSymlinksInPath().standardizedFileURL.path
        let expectedGeneration = URL(fileURLWithPath: configuration.generation.string)
            .standardizedFileURL.path
        guard resolvedActive == expectedGeneration else { return false }
        let fileManager = FileManager.default
        return fileManager.fileExists(
            atPath: configuration.active.appending("swift-sdks").string)
            && fileManager.fileExists(
                atPath: configuration.active.appending("toolchain/usr/bin/swift").string)
            && fileManager.fileExists(
                atPath: configuration.generation.appending(
                    ".nucleus-target-sdk-generation"
                ).string)
    }

    private static func reusableActiveGeneration(
        _ configuration: SwiftTargetSDKGenerationConfiguration
    ) throws -> PreparedComponent {
        let activation = try activationTask(configuration)
        let task = activation.task
        let discoveries = try discoveryTasks(
            configuration,
            activation: activation)
        let ready = try readyTask(
            configuration,
            activation: activation,
            discoveries: discoveries)
        let facet = try nativeSysrootTask(configuration, ready: ready)
        let tasks = [task] + discoveries.map(\.task) + [ready.task, facet.task]
        return PreparedComponent(
            component: try ComponentDefinition(
                descriptor: descriptor,
                tasks: tasks,
                entrypoints: [
                    ComponentEntrypoint(
                        id: .build,
                        roots: [ready.task.id, facet.task.id])
                ],
                storage: storage(configuration, tasks: tasks)),
            activeSDK: ready.activeSDK,
            activeSwift: ready.activeSwift,
            nativeSysroot: facet.root)
    }

    /// Publishes the native half of the active sysroot under its own identity.
    ///
    /// Every C and C++ consumer reads the sysroot and nothing else out of the
    /// SDK, so pointing them at the whole bundle makes a change to the Swift
    /// half -- or to an input that touches neither half -- re-key builds that
    /// contain no Swift. This task's output path is named by a digest over what
    /// determines the native content alone, so its identity holds across every
    /// other change.
    ///
    /// It runs every time and re-points at whichever generation is active,
    /// which is what keeps the facet current while its identity stays put: the
    /// two are independent exactly as Phase 1 requires of an always-run task.
    private static func nativeSysrootTask(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        ready: ReadyArtifact
    ) throws -> NativeSysrootArtifact {
        var builder = TaskBuilder(
            id: TaskID(rawValue: "swift-sdk.publish-native-sysroot"),
            component: component)
        builder.after(ready.activeSDK.ordering)
        let root: ArtifactReference = try builder.output(
            "native-sysroot",
            path: configuration.nativeSysroot,
            validation: .symlinkTarget)
        let task = builder.build(
            postconditions: [
                PathPostcondition(
                    path: configuration.nativeSysroot,
                    validation: .symlinkTarget)
            ],
            locks: [
                .shared(configuration.active.removingLastComponent().appending("rebuild.lock"))
            ],
            assessmentPolicy: .always,
            action: try AnyColliderAction(
                PublishNativeSysrootAction(
                    activeSDK: configuration.active.appending("swift-sdks"),
                    facet: configuration.nativeSysroot)))
        return NativeSysrootArtifact(task: task, root: root)
    }

    private static func storage(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        tasks: [TaskDeclaration]
    ) -> [StorageDeclaration] {
        let artifactRoot = configuration.active.removingLastComponent()
        let linuxToolchains = artifactRoot.appending("linux-toolchains")
        func producers(_ matches: (String) -> Bool, runtime: String) -> Set<StorageProducer> {
            let resolved = Set(
                tasks.compactMap { matches($0.id.rawValue) ? StorageProducer.task($0.id) : nil })
            return resolved.isEmpty ? [.runtime(runtime)] : resolved
        }
        func writableProducers(
            in root: FilePath,
            runtime: String
        ) -> Set<StorageProducer> {
            let containment = FilePathContainmentRoot(root)
            let resolved: Set<StorageProducer> = Set(
                tasks.compactMap { task -> StorageProducer? in
                    let writesRoot =
                        task.action?.requirements.effects.contains {
                            $0.access != .read && containment.contains($0.scope.root)
                        } == true
                    return writesRoot ? .task(task.id) : nil
                })
            return resolved.isEmpty ? [.runtime(runtime)] : resolved
        }

        return [
            StorageDeclaration(
                id: "swift-target-sdk-discovery",
                owner: descriptor.id,
                producers: producers(
                    { $0.hasPrefix("swift-sdk.discover-") },
                    runtime: "swift-sdk-discovery"),
                storageClass: .published,
                root: configuration.sdkDiscoveryRoot,
                safetyRoot: configuration.sdkDiscoveryRoot.removingLastComponent(),
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "swift-target-sdk-displaced-discovery",
                owner: descriptor.id,
                producers: producers(
                    { $0.hasPrefix("swift-sdk.discover-") },
                    runtime: "swift-sdk-discovery"),
                storageClass: .published,
                root: configuration.displacedRoot,
                safetyRoot: configuration.displacedRoot.removingLastComponent(),
                retentionPolicy: .protected),
            StorageDeclaration(
                id: "swift-target-sdk-active",
                owner: descriptor.id,
                producers: producers(
                    { $0 == "swift-sdk.activate-target-sdks" },
                    runtime: "swift-sdk-generation-lifecycle"),
                storageClass: .published,
                root: configuration.active,
                safetyRoot: artifactRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "swift-target-sdk-native-sysroots",
                owner: descriptor.id,
                producers: producers(
                    { $0 == "swift-sdk.publish-native-sysroot" },
                    runtime: "swift-sdk-generation-lifecycle"),
                storageClass: .published,
                root: configuration.nativeSysroot.removingLastComponent(),
                safetyRoot: artifactRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "swift-target-sdk-linux-toolchains",
                owner: descriptor.id,
                producers: writableProducers(
                    in: linuxToolchains,
                    runtime: "swift-sdk-linux-toolchains"),
                storageClass: .incremental,
                root: linuxToolchains,
                safetyRoot: artifactRoot,
                retentionPolicy: .singleWorkingSet),
            StorageDeclaration(
                id: "swift-target-sdk-generations",
                owner: descriptor.id,
                producers: writableProducers(
                    in: artifactRoot.appending("generations"),
                    runtime: "swift-sdk-generation-lifecycle"),
                storageClass: .generation,
                root: artifactRoot.appending("generations"),
                safetyRoot: artifactRoot,
                retentionPolicy: .keepActiveAndRollback(count: 0),
                activeGenerationLink: configuration.active,
                generationNaming: .contentIdentity,
                // The candidate is named for the artifact identity alone, so
                // a pattern expecting a timestamp and a process could never
                // match one and retention never reclaimed an interrupted
                // build's leftovers.
                interruptedCandidateNaming: DirectoryNamePattern(
                    rawValue: #"^\.candidate-[0-9a-f]{24}$"#)),
        ]
    }

    public static func generation(
        _ configuration: SwiftTargetSDKGenerationConfiguration
    ) throws -> SwiftTargetSDKTaskSet {
        try validate(configuration.inputs)
        guard configuration.androidAPILevel >= 24 else {
            throw SwiftTargetSDKRecipeFailure.invalidInput(
                "Swift Android SDK API level must be at least 24")
        }
        guard
            configuration.linuxTargets.map(\.target) == configuration.inputs.linuxTargets
        else {
            throw SwiftTargetSDKRecipeFailure.invalidInput(
                "Linux build paths do not match the declared target order")
        }

        let downloads = try downloadTasks(configuration)
        let sysroots = try downloads.linux.map {
            try linuxSysrootTask(configuration, downloads: $0)
        }
        let toolchains = try configuration.linuxTargets.map { target in
            try linuxToolchainTask(
                target: target,
                archive: try linuxDownloads(
                    for: target.target.architecture,
                    in: downloads
                ).toolchain)
        }
        let assembly = try assemblyTask(
            configuration,
            downloads: downloads,
            sysroots: sysroots,
            toolchains: toolchains)
        let validation = try validationTasks(configuration, assembly: assembly)
        let activation = try activationTask(configuration, after: validation)
        let discoveries = try discoveryTasks(configuration, activation: activation)
        let ready = try readyTask(
            configuration,
            activation: activation,
            discoveries: discoveries)
        let facet = try nativeSysrootTask(configuration, ready: ready)

        let tasks =
            downloads.tasks
            + sysroots.map(\.task)
            + toolchains.map(\.task)
            + [assembly.task] + validation.tasks + [activation.task]
            + discoveries.map(\.task)
            + [ready.task, facet.task]
        return SwiftTargetSDKTaskSet(
            tasks: tasks,
            selected: [ready.task.id, facet.task.id],
            activeSDK: ready.activeSDK,
            activeSwift: ready.activeSwift,
            nativeSysroot: facet.root)
    }

    private struct Downloads {
        let host: DownloadArtifact
        let android: DownloadArtifact
        let linux: [LinuxDownloads]

        var tasks: [TaskDeclaration] {
            [host.task, android.task] + linux.flatMap(\.tasks)
        }

        var artifacts: [ArtifactReference] {
            [host.artifact, android.artifact] + linux.flatMap(\.allPackages)
        }
    }

    private struct DownloadArtifact {
        let task: TaskDeclaration
        let artifact: ArtifactReference
    }

    private struct ToolchainArtifact {
        let task: TaskDeclaration
        let root: ArtifactReference
    }

    private struct AssemblyArtifacts {
        let task: TaskDeclaration
        let hostSwift: ExecutableReference
        let linuxSDK: ArtifactReference
        let androidSDK: ArtifactReference
    }

    private struct ValidationArtifacts {
        let tasks: [TaskDeclaration]
        let executables: [ExecutableReference]
    }

    private struct ActivationArtifact {
        let task: TaskDeclaration
        let generationMarker: ArtifactReference
    }

    private struct ReadyArtifact {
        let task: TaskDeclaration
        let activeSDK: ArtifactReference
        let activeSwift: ExecutableReference
    }

    private struct NativeSysrootArtifact {
        let task: TaskDeclaration
        let root: ArtifactReference
    }

    private struct DiscoveryArtifact {
        let task: TaskDeclaration
        let link: ArtifactReference
    }

    private struct LinuxDownloads {
        let architecture: SwiftTargetSDKInputs.LinuxArchitecture
        let toolchain: DownloadArtifact
        let packages: [DownloadArtifact]

        var tasks: [TaskDeclaration] {
            [toolchain.task] + packages.map(\.task)
        }

        var allPackages: [ArtifactReference] {
            packages.map(\.artifact)
        }
    }

    private struct LinuxSysroot {
        let architecture: SwiftTargetSDKInputs.LinuxArchitecture
        let task: TaskDeclaration
        let root: ArtifactReference
    }

    private static func validate(_ inputs: SwiftTargetSDKInputs) throws {
        guard !inputs.snapshot.isEmpty,
            !inputs.ubuntuSnapshot.isEmpty,
            inputs.linuxTargets.allSatisfy({
                $0.ubuntuPackages.allSatisfy { $0.path.hasPrefix("pool/") }
            }),
            inputs.linuxTargets.map(\.architecture).sorted(by: { $0.rawValue < $1.rawValue })
                == SwiftTargetSDKInputs.LinuxArchitecture.allCases.sorted(by: {
                    $0.rawValue < $1.rawValue
                }),
            inputs.linuxTargets.allSatisfy({ !$0.ubuntuPackages.isEmpty })
        else {
            throw SwiftTargetSDKRecipeFailure.invalidInput(
                "Swift target SDK inputs are incomplete")
        }
    }

    private static func downloadTasks(
        _ configuration: SwiftTargetSDKGenerationConfiguration
    ) throws -> Downloads {
        let host = try downloadTask(
            id: "swift-sdk.download-host",
            input: configuration.inputs.artifacts.macOSHostPackage,
            destination: configuration.downloadRoot.appending("host-macos.pkg"))
        let android = try downloadTask(
            id: "swift-sdk.download-android-sdk",
            input: configuration.inputs.artifacts.androidSDK,
            destination: configuration.downloadRoot.appending("android-sdk.tar.gz"))
        let linux = try configuration.inputs.linuxTargets.map { target in
            let architecture = target.architecture.rawValue
            let toolchain = try downloadTask(
                id: "swift-sdk.download-linux-\(architecture)-toolchain",
                input: target.swiftToolchain,
                destination: configuration.downloadRoot.appending(
                    "swift-linux-\(architecture).tar.gz"))
            let packages = try target.ubuntuPackages.enumerated().map { index, package in
                try downloadTask(
                    id: "swift-sdk.download-ubuntu-\(architecture)-\(index)",
                    input: SwiftTargetSDKInputs.Input(
                        maximumResponseSize: 32 * 1_024 * 1_024,
                        sha256: package.sha256,
                        url: configuration.inputs.url(for: package)),
                    destination: configuration.downloadRoot.appending(
                        "ubuntu/\(architecture)/\(package.fileName)"))
            }
            return LinuxDownloads(
                architecture: target.architecture,
                toolchain: toolchain,
                packages: packages)
        }
        return Downloads(
            host: host,
            android: android,
            linux: linux)
    }

    private static func downloadTask(
        id: String,
        input: SwiftTargetSDKInputs.Input,
        destination: FilePath
    ) throws -> DownloadArtifact {
        guard let url = URL(string: input.url),
            let digest = ArtifactDigest(sha256Hex: input.sha256)
        else {
            throw SwiftTargetSDKRecipeFailure.invalidInput(
                "invalid download input for \(id)")
        }
        let specification = try DownloadSpec(
            url: url,
            permittedRedirectOrigins: [
                "https://download.swift.org",
                "https://gb.archive.ubuntu.com",
                "https://ports.ubuntu.com",
                "https://security.ubuntu.com",
                "https://swift.org",
            ],
            expectedDigest: digest,
            maximumResponseSize: input.maximumResponseSize,
            acceptedMediaTypes: [
                "application/gzip",
                "application/octet-stream",
                "application/vnd.debian.binary-package",
                "application/vnd.apple.installer+xml",
                "application/x-apple-diskimage",
                "application/x-debian-package",
                "application/x-gzip",
                "application/x-xar",
            ],
            requestTimeoutSeconds: 300,
            inactivityTimeoutSeconds: 60,
            maximumRedirects: 5,
            maximumRetries: 2,
            resumption: .validatorRequired)
        var builder = TaskBuilder(
            id: TaskID(rawValue: id),
            component: component)
        let artifact: ArtifactReference = try builder.output(
            "download",
            path: destination,
            validation: .regularFile)
        let task = builder.build(
            locks: [.checkout("swift-target-sdk-downloads")],
            action:
                try AnyColliderAction(
                    DownloadSwiftTargetSDKInputAction(
                        specification: specification,
                        destination: destination)))
        return DownloadArtifact(task: task, artifact: artifact)
    }

    private static func linuxSysrootTask(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        downloads: LinuxDownloads
    ) throws -> LinuxSysroot {
        let packages = downloads.allPackages
        let outputRoot = configuration.downloadRoot.appending(
            "sysroot/\(downloads.architecture.rawValue)")
        var builder = TaskBuilder(
            id: TaskID(
                rawValue: "swift-sdk.ubuntu-\(downloads.architecture.rawValue)-sysroot"),
            component: component)
        for package in packages {
            builder.consume(package)
        }
        let root: ArtifactReference = try builder.output(
            "sysroot",
            path: outputRoot.appending("root"),
            validation: .nonEmptyDirectory)
        let task = builder.build(
            inputs: [],
            assessmentPolicy: .incremental,
            action: try AnyColliderAction(
                AssembleLinuxSysrootAction(
                    packages: packages.map(\.path),
                    outputRoot: outputRoot)))
        return LinuxSysroot(
            architecture: downloads.architecture,
            task: task,
            root: root)
    }

    /// Unpacks the runtime half of a target's official Linux toolchain, the
    /// part a target SDK carries. The compiler and host tools stay in the
    /// archive.
    private static func linuxToolchainTask(
        target: SwiftLinuxTargetBuildConfiguration,
        archive: DownloadArtifact
    ) throws -> ToolchainArtifact {
        let architecture = target.target.architecture
        var builder = TaskBuilder(
            id: TaskID(
                rawValue: "swift-sdk.unpack-linux-\(architecture.rawValue)-toolchain"),
            component: component)
        builder.consume(archive.artifact)
        let root: ArtifactReference = try builder.output(
            "toolchain",
            path: target.toolchain,
            validation: .nonEmptyDirectory)
        let _: ArtifactReference = try builder.output(
            "swift-core-runtime",
            path: target.toolchain.appending("usr/lib/swift/linux/libswiftCore.so"),
            validation: .regularFile)
        let task = builder.build(
            inputs: [],
            locks: [.checkout("swift-target-sdk-linux-toolchains")],
            assessmentPolicy: .incremental,
            action: try AnyColliderAction(
                UnpackSwiftLinuxToolchainAction(
                    archive: archive.artifact.path,
                    toolchain: target.toolchain)))
        return ToolchainArtifact(task: task, root: root)
    }

    private static func assemblyTask(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        downloads: Downloads,
        sysroots: [LinuxSysroot],
        toolchains: [ToolchainArtifact]
    ) throws -> AssemblyArtifacts {
        let hostToolchain = configuration.candidate.appending("toolchain")
        let sdkRoot = configuration.candidate.appending("swift-sdks")
        let androidBundle = "\(configuration.inputs.androidBundleID).artifactbundle"
        let linuxBundle = "\(configuration.inputs.linuxBundleID).artifactbundle"

        var hostEnvironment = configuration.environment
        hostEnvironment["ANDROID_NDK_HOME"] = configuration.ndkRoot.string
        hostEnvironment["PATH"] =
            hostToolchain.appending("usr/bin").string + ":"
            + (hostEnvironment["PATH"] ?? "/usr/bin:/bin")
        hostEnvironment.removeValue(forKey: "SWIFTCI_USE_LOCAL_DEPS")

        var assemblyTargets: [SwiftSDKAssemblyTarget] = []
        for target in configuration.linuxTargets {
            let architecture = target.target.architecture
            guard
                let sysroot = sysroots.first(where: {
                    $0.architecture == architecture
                })
            else {
                throw SwiftTargetSDKRecipeFailure.invalidInput(
                    "missing the Linux sysroot for \(architecture.rawValue)")
            }
            assemblyTargets.append(
                SwiftSDKAssemblyTarget(
                    architecture: architecture.rawValue,
                    gnuArchitecture: architecture.gnuArchitecture,
                    triple: architecture.triple,
                    toolchain: target.toolchain,
                    sysroot: sysroot.root.path))
        }
        let manifest = try linuxArtifactBundleManifest(configuration.inputs)
        let metadata = try linuxSwiftSDKMetadata(configuration.inputs)

        var builder = TaskBuilder(
            id: TaskID(rawValue: "swift-sdk.assemble-target-sdks"),
            component: component)
        for artifact in downloads.artifacts {
            builder.consume(artifact)
        }
        for sysroot in sysroots {
            builder.consume(sysroot.root)
        }
        for toolchain in toolchains {
            builder.consume(toolchain.root)
        }
        let hostSwift: ExecutableReference = try builder.executableOutput(
            "host-swift",
            path: hostToolchain.appending("usr/bin/swift"))
        let linuxSDK: ArtifactReference = try builder.output(
            "linux-sdk",
            path: sdkRoot.appending(linuxBundle),
            validation: .nonEmptyDirectory)
        let androidSDK: ArtifactReference = try builder.output(
            "android-sdk",
            path: sdkRoot.appending(androidBundle),
            validation: .nonEmptyDirectory)
        let task = builder.build(
            inputs: [
                .file(configuration.inputsFile),
                .file(configuration.ndkRoot.appending("source.properties")),
                .sourceCheckout(configuration.pkgConfigDirectory),
            ],
            locks: [.checkout("swift-target-sdk-assembly")],
            action:
                try AnyColliderAction(
                    AssembleSwiftTargetSDKsAction(
                        candidate: configuration.candidate,
                        hostArchive: downloads.host.artifact.path,
                        androidArchive: downloads.android.artifact.path,
                        ndkRoot: configuration.ndkRoot,
                        snapshot: configuration.inputs.snapshot,
                        linuxBundleID: configuration.inputs.linuxBundleID,
                        androidBundleID: configuration.inputs.androidBundleID,
                        pkgConfigDirectory: configuration.pkgConfigDirectory,
                        targets: assemblyTargets,
                        linuxManifest: manifest,
                        linuxMetadata: metadata,
                        environment: hostEnvironment))
        )
        return AssemblyArtifacts(
            task: task,
            hostSwift: hostSwift,
            linuxSDK: linuxSDK,
            androidSDK: androidSDK)
    }

    private static func linuxArtifactBundleManifest(
        _ inputs: SwiftTargetSDKInputs
    ) throws -> [UInt8] {
        try jsonBytes([
            "schemaVersion": "1.0",
            "artifacts": [
                inputs.linuxBundleID: [
                    "type": "swiftSDK",
                    "version": inputs.snapshot,
                    "variants": [["path": "swift-linux"]],
                ]
            ],
        ])
    }

    private static func linuxSwiftSDKMetadata(
        _ inputs: SwiftTargetSDKInputs
    ) throws -> [UInt8] {
        var targetTriples: [String: Any] = [:]
        for target in inputs.linuxTargets {
            let triple = target.architecture.triple
            let sdkRoot =
                "\(triple)/\(NucleusLinuxABI.sdkDirectoryName)"
            targetTriples[triple] = [
                "sdkRootPath": sdkRoot,
                "librarySearchPaths": [
                    "\(sdkRoot)/usr/lib/swift/linux",
                    "\(sdkRoot)/usr/lib/\(target.architecture.gnuArchitecture)",
                ],
                "swiftResourcesPath": "\(sdkRoot)/usr/lib/swift",
                "swiftStaticResourcesPath": "\(sdkRoot)/usr/lib/swift_static",
                "toolsetPaths": ["\(triple)/toolset.json"],
            ]
        }
        return try jsonBytes([
            "schemaVersion": "4.0",
            "targetTriples": targetTriples,
        ])
    }

    private static func jsonBytes(_ object: Any) throws -> [UInt8] {
        var data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys])
        data.append(0x0A)
        return Array(data)
    }

    private static func linuxDownloads(
        for architecture: SwiftTargetSDKInputs.LinuxArchitecture,
        in downloads: Downloads
    ) throws -> LinuxDownloads {
        guard
            let target = downloads.linux.first(where: {
                $0.architecture == architecture
            })
        else {
            throw SwiftTargetSDKRecipeFailure.invalidInput(
                "missing Linux downloads for \(architecture.rawValue)")
        }
        return target
    }

    private static func validationTasks(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        assembly: AssemblyArtifacts
    ) throws -> ValidationArtifacts {
        let hostSwift = assembly.hostSwift.path
        let hostLinker = hostSwift.removingLastComponent().appending("ld.lld")
        let sdkRoot = configuration.candidate.appending("swift-sdks")
        let validationRoot = configuration.candidate.appending("validation")
        let hostToolsetBytes = try jsonBytes([
            "schemaVersion": "1.0",
            "linker": ["path": hostLinker.string],
        ])
        let productsRoot = validationRoot.appending("products")
        var environment = configuration.environment
        environment["ANDROID_NDK_HOME"] = configuration.ndkRoot.string

        let targets:
            [(
                id: String,
                sdk: String,
                triple: String,
                sdkArtifact: ArtifactReference
            )] = [
                (
                    "linux-arm64",
                    configuration.inputs.linuxBundleID,
                    "aarch64-unknown-linux-gnu",
                    assembly.linuxSDK
                ),
                (
                    "linux-x86_64",
                    configuration.inputs.linuxBundleID,
                    "x86_64-unknown-linux-gnu",
                    assembly.linuxSDK
                ),
                (
                    "android-arm64",
                    configuration.inputs.androidBundleID,
                    "aarch64-unknown-linux-android\(configuration.androidAPILevel)",
                    assembly.androidSDK
                ),
                (
                    "android-amd64",
                    configuration.inputs.androidBundleID,
                    "x86_64-unknown-linux-android\(configuration.androidAPILevel)",
                    assembly.androidSDK
                ),
            ]
        var tasks: [TaskDeclaration] = []
        var executables: [ExecutableReference] = []
        for target in targets {
            let scratch = validationRoot.appending(target.id)
            let executablePath = productsRoot.appending(target.id).appending("hello")
            var builder = TaskBuilder(
                id: TaskID(rawValue: "swift-sdk.validate-\(target.id)-consumer"),
                component: component)
            builder.consume(assembly.hostSwift)
            builder.consume(target.sdkArtifact)
            let executable: ExecutableReference = try builder.executableOutput(
                "executable",
                path: executablePath)
            tasks.append(
                builder.build(
                    inputs: [.sourceCheckout(configuration.validationFixture)],
                    locks: [.checkout("swift-target-sdk-generations")],
                    action: try AnyColliderAction(
                        ValidateSwiftTargetSDKConsumerAction(
                            hostSwift: hostSwift,
                            hostToolset: scratch.appending("host-toolset.json"),
                            hostToolsetBytes: hostToolsetBytes,
                            sdkRoot: sdkRoot,
                            scratch: scratch,
                            fixture: configuration.validationFixture,
                            ndkRoot: configuration.ndkRoot,
                            sdk: target.sdk,
                            triple: target.triple,
                            executable: executablePath,
                            environment: environment))))
            executables.append(executable)
        }

        return ValidationArtifacts(tasks: tasks, executables: executables)
    }

    /// The task that asserts which generation is the active Swift SDK.
    ///
    /// One generation has one identity, whichever path established it. The
    /// generation directory is named by a digest over everything that defines
    /// it -- the pinned inputs, the generator source, the NDK
    /// and host toolchain -- so that name, carried here by the marker's output
    /// path, is what identifies the assertion. Producing the generation in this
    /// run rather than finding it already published is a difference in the work
    /// the run had to do, not in which SDK is active.
    ///
    /// The generation subgraph is therefore ordered before this task rather
    /// than consumed by it. Consuming it made the marker's recorded identity
    /// depend on whether the run built the generation or reused it, and every
    /// consumer of the SDK re-executed on each alternation while the toolchain
    /// on disk never changed.
    private static func activationTask(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        after validation: ValidationArtifacts? = nil
    ) throws -> ActivationArtifact {
        var builder = TaskBuilder(
            id: TaskID(rawValue: "swift-sdk.activate-target-sdks"),
            component: component)
        for executable in validation?.executables ?? [] {
            builder.after(executable.artifact.ordering)
        }
        let marker: ArtifactReference = try builder.output(
            "generation-marker",
            path: configuration.generation.appending(
                ".nucleus-target-sdk-generation"),
            validation: .regularFile)
        let task = builder.build(
            inputs: [.file(configuration.inputsFile)],
            postconditions: [
                PathPostcondition(
                    path: configuration.active,
                    validation: .symlinkTarget)
            ],
            locks: [
                .shared(configuration.active.removingLastComponent().appending("rebuild.lock"))
            ],
            assessmentPolicy: .always,
            action:
                try AnyColliderAction(
                    ActivateSwiftSDKGenerationAction(
                        candidate: configuration.candidate,
                        generation: configuration.generation,
                        active: configuration.active)))
        return ActivationArtifact(
            task: task,
            generationMarker: marker)
    }

    private static func discoveryTasks(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        activation: ActivationArtifact
    ) throws -> [DiscoveryArtifact] {
        try [configuration.inputs.linuxBundleID, configuration.inputs.androidBundleID]
            .map { bundleID in
                let name = "\(bundleID).artifactbundle"
                let link = configuration.sdkDiscoveryRoot.appending(name)
                let target = configuration.active.appending(
                    "swift-sdks/\(name)")
                var builder = TaskBuilder(
                    id: TaskID(rawValue: "swift-sdk.discover-\(bundleID)"),
                    component: component)
                builder.consume(activation.generationMarker)
                let artifact: ArtifactReference = try builder.output(
                    "discovery-link",
                    path: link,
                    validation: .symlinkTarget)
                let task = builder.build(
                    postconditions: [
                        PathPostcondition(path: link, validation: .symlinkTarget)
                    ],
                    locks: [.checkout("swift-target-sdk-discovery")],
                    assessmentPolicy: .always,
                    action:
                        try AnyColliderAction(
                            PublishSwiftSDKDiscoveryAction(
                                path: link,
                                target: target.string,
                                displacedItem: configuration.displacedRoot.appending(name))))
                return DiscoveryArtifact(task: task, link: artifact)
            }
    }

    private static func readyTask(
        _ configuration: SwiftTargetSDKGenerationConfiguration,
        activation: ActivationArtifact,
        discoveries: [DiscoveryArtifact]
    ) throws -> ReadyArtifact {
        var builder = TaskBuilder(
            id: TaskID(rawValue: "swift-sdk.publish-active-generation"),
            component: component)
        builder.consume(activation.generationMarker)
        for discovery in discoveries {
            builder.consume(discovery.link)
        }
        let activeSDK: ArtifactReference = try builder.output(
            "active-sdk",
            path: configuration.active.appending("swift-sdks"),
            validation: .nonEmptyDirectory)
        let activeSwift: ExecutableReference = try builder.executableOutput(
            "active-swift",
            path: configuration.active.appending("toolchain/usr/bin/swift"))
        return ReadyArtifact(
            task: builder.build(recordsActiveArtifact: true),
            activeSDK: activeSDK,
            activeSwift: activeSwift)
    }

    private static func fileName(from value: String) throws -> String {
        guard let url = URL(string: value), !url.lastPathComponent.isEmpty else {
            throw SwiftTargetSDKRecipeFailure.invalidInput(
                "download URL has no file name: \(value)")
        }
        return url.lastPathComponent
    }
}

private struct UnpackSwiftLinuxToolchainAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let archive: FilePath
        let toolchain: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: archive)
            encoder.append(path: toolchain)
            encoder.appendSequence(UnpackSwiftLinuxToolchainAction.members) {
                $0.append($1)
            }
        }
    }

    static let kind: ActionKind = "swift-sdk.unpack-linux-toolchain"

    /// The toolchain's target half: the Swift runtime, its static and
    /// resource directories, and the headers a target SDK carries.
    static let members = [
        "usr/include",
        "usr/lib/clang",
        "usr/lib/swift",
        "usr/lib/swift_static",
    ]

    let archive: FilePath
    let toolchain: FilePath

    var identity: Identity {
        Identity(archive: archive, toolchain: toolchain)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "tar",
                    executable: .path(FilePath("/usr/bin/tar")),
                    role: .operational)
            ],
            effects: [
                ActionEffect(.read, scope: .input(archive)),
                ActionEffect(
                    .readWrite,
                    scope: .output(toolchain.removingLastComponent())),
            ],
            executionPlatform: .macOSARM64Native)
    }

    /// The archive's single top-level directory is the release name, which
    /// `--strip-components` removes so the result is rooted at `usr`.
    func execute(in context: ActionContext) async throws {
        let parent = toolchain.removingLastComponent()
        try context.files.createDirectory(parent)
        let staging = parent.appending(".toolchain-staging")
        try context.files.remove(staging)
        defer { try? context.files.remove(staging) }
        try context.files.createDirectory(staging)
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .path(FilePath("/usr/bin/tar")),
                arguments: [
                    "-xzf", archive.string, "-C", staging.string,
                    "--strip-components", "1",
                ]
                    + Self.members.flatMap { ["--include", "*/\($0)"] },
                workingDirectory: parent,
                environment: [:],
                output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(
                reason: "unpacking the official Linux toolchain failed")
        }
        try context.files.remove(toolchain)
        try context.files.move(from: staging, to: toolchain)
    }
}

private struct DownloadSwiftTargetSDKInputAction: ColliderAction {
    static let kind: ActionKind = "swift-sdk.download-input"

    let identity: DownloadActionIdentity

    init(specification: DownloadSpec, destination: FilePath) {
        identity = DownloadActionIdentity(
            specification: specification,
            destination: destination)
    }

    var requirements: ActionRequirements {
        return ActionRequirements(
            effects: [
                ActionEffect(.readWrite, scope: .output(identity.destination))
            ],
            networkAccess: .contentAddressed,
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        try await context.downloads.download(
            identity.specification,
            to: identity.destination)
    }

    func validateOutputs(using files: ActionFileSystem) throws {
        try identity.validateOutput(using: files)
    }
}

private struct ActivateSwiftSDKGenerationAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let candidate: FilePath
        let generation: FilePath
        let active: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: candidate)
            encoder.append(path: generation)
            encoder.append(path: active)
        }
    }

    static let kind: ActionKind = "swift-sdk.activate-generation"

    let candidate: FilePath
    let generation: FilePath
    let active: FilePath

    var identity: Identity {
        Identity(candidate: candidate, generation: generation, active: active)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.readWrite, scope: .output(candidate)),
                // Read as well as write: whether a candidate was staged decides
                // whether this generation still has to be published.
                ActionEffect(.readWrite, scope: .output(generation)),
                ActionEffect(.write, scope: .publication(active)),
            ], executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        // A run that found this generation already published staged no
        // candidate, so the assertion this action makes is already true. The
        // generation's own marker is what proves it, and requiring it keeps a
        // genuinely missing candidate an error rather than a silent success.
        guard try context.files.metadata(for: candidate)?.type == .directory else {
            let published = generation.appending(".nucleus-target-sdk-generation")
            guard try context.files.metadata(for: published)?.type == .regular else {
                throw SwiftTargetSDKRecipeFailure.invalidInput(
                    "no target SDK candidate at \(candidate), and \(generation) "
                        + "has no generation marker to activate")
            }
            return
        }
        let marker = candidate.appending(".nucleus-target-sdk-generation")
        guard try context.files.metadata(for: marker)?.type == .regular else {
            throw SwiftTargetSDKRecipeFailure.invalidInput(
                "target SDK candidate has no generation marker at \(marker)")
        }
        for stagingDirectory in [
            "generated-linux", "host-package", "host-payload", "validation",
        ] {
            try context.files.remove(candidate.appending(stagingDirectory))
        }
        try context.files.publishGeneration(
            candidate: candidate,
            generation: generation,
            active: active)
    }
}

private struct PublishNativeSysrootAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let activeSDK: FilePath
        let facet: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: activeSDK)
            encoder.append(path: facet)
        }
    }

    static let kind: ActionKind = "swift-sdk.publish-native-sysroot"

    let activeSDK: FilePath
    let facet: FilePath

    var identity: Identity {
        Identity(activeSDK: activeSDK, facet: facet)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.read, scope: .input(activeSDK)),
                ActionEffect(.write, scope: .publication(facet)),
            ], executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        guard try context.files.metadata(for: activeSDK)?.type == .directory else {
            throw SwiftTargetSDKRecipeFailure.invalidInput(
                "no active Swift SDK bundle at \(activeSDK) to face")
        }
        try context.files.replaceSymlink(at: facet, target: activeSDK.string)
    }
}

private struct SwiftSDKAssemblyTarget: Hashable, Sendable {
    let architecture: String
    let gnuArchitecture: String
    let triple: String
    let toolchain: FilePath
    let sysroot: FilePath
}

package struct PublishSwiftSDKDiscoveryAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let path: FilePath
        let target: String
        let displacedItem: FilePath

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: path)
            // The symbolic link's target is a path, and identity resolves paths
            // through the declared placement roots. Appending it as an ordinary
            // string kept the host's own directory in the identity, so the same
            // link published from a second checkout hashed differently.
            encoder.append(path: FilePath(target))
            encoder.append(path: displacedItem)
        }
    }

    package static let kind: ActionKind = "swift-sdk.publish-discovery"

    private let path: FilePath
    private let target: String
    private let displacedItem: FilePath

    package init(path: FilePath, target: String, displacedItem: FilePath) {
        self.path = path
        self.target = target
        self.displacedItem = displacedItem
    }

    package var identity: Identity {
        Identity(path: path, target: target, displacedItem: displacedItem)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.readWrite, scope: .publication(path)),
                ActionEffect(.readWrite, scope: .publication(displacedItem)),
            ], executionPlatform: .macOSARM64Native)
    }

    package func execute(in context: ActionContext) async throws {
        let existing = try context.files.metadataWithoutFollowingSymlinks(for: path)
        if existing?.type == .symbolicLink {
            try context.files.replaceSymlink(at: path, target: target)
            return
        }
        var displaced = false
        if existing != nil {
            guard
                try context.files.metadataWithoutFollowingSymlinks(
                    for: displacedItem) == nil
            else {
                throw SwiftTargetSDKRecipeFailure.invalidInput(
                    "cannot preserve \(path); displacement already exists at "
                        + displacedItem.string)
            }
            try context.files.move(from: path, to: displacedItem)
            displaced = true
        }
        do {
            try context.files.replaceSymlink(at: path, target: target)
        } catch {
            if displaced {
                try? context.files.move(from: displacedItem, to: path)
            }
            throw error
        }
    }
}

private func linuxTripleSwiftSDKMetadata(
    triple: String,
    gnuArchitecture: String
) throws -> [UInt8] {
    let sdkRoot = NucleusLinuxABI.sdkDirectoryName
    var data = try JSONSerialization.data(
        withJSONObject: [
            "schemaVersion": "4.0",
            "targetTriples": [
                triple: [
                    "sdkRootPath": sdkRoot,
                    "librarySearchPaths": [
                        "\(sdkRoot)/usr/lib/swift/linux",
                        "\(sdkRoot)/usr/lib/\(gnuArchitecture)",
                    ],
                    "swiftResourcesPath": "\(sdkRoot)/usr/lib/swift",
                    "swiftStaticResourcesPath":
                        "\(sdkRoot)/usr/lib/swift_static",
                    "toolsetPaths": ["toolset.json"],
                ]
            ],
        ],
        options: [.prettyPrinted, .sortedKeys])
    data.append(0x0A)
    return Array(data)
}

/// Lays one architecture's pinned Ubuntu packages out as a compiler sysroot:
/// every package's payload merged into one tree, without the contents a
/// sysroot must not carry, with absolute symbolic links made relative to the
/// sysroot and `lib` and `lib64` pointing into `usr` as on the distribution.
private struct AssembleLinuxSysrootAction: ColliderAction, ColliderActionIdentity {
    static let kind: ActionKind = "swift-sdk.assemble-linux-sysroot"

    let packages: [FilePath]
    let outputRoot: FilePath

    var identity: Self { self }

    var root: FilePath { outputRoot.appending("root") }

    func encode(into encoder: inout IdentityEncoder) {
        encoder.appendSequence(packages) { $0.append(path: $1) }
        encoder.append(path: outputRoot)
        encoder.appendSequence(sanitizedSDKPackageExclusions) { $0.append($1) }
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: packages.map { ActionEffect(.read, scope: .input($0)) }
                + [ActionEffect(.readWrite, scope: .output(outputRoot))],
            executionPlatform: .macOSARM64Native)
    }

    /// Unpacks in process because the payload is `data.tar.zst` and macOS
    /// `tar` decompresses zstd by running an external `zstd` the task PATH
    /// does not carry. Each package's payload merges into the one root, the
    /// later entry winning, as `dpkg` would install them.
    func execute(in context: ActionContext) async throws {
        let files = context.files
        try files.remove(outputRoot)
        let staging = outputRoot.appending(".packages")
        try files.createDirectory(staging)
        try files.createDirectory(root)
        for (index, package) in packages.enumerated() {
            let unpacked = staging.appending("package-\(index)")
            try files.createDirectory(unpacked)
            #if os(macOS)
            _ = try ArchiveReader(file: URL(fileURLWithPath: package.string))
                .extractContents(to: URL(fileURLWithPath: unpacked.string))
            #else
            throw AssembleLinuxSysrootFailure.unsupportedRole
            #endif
            guard
                let data = try files.listDirectory(unpacked).first(where: {
                    $0.path.lastComponent?.string.hasPrefix("data.tar") == true
                })
            else { throw AssembleLinuxSysrootFailure.invalidPackage(package) }
            #if os(macOS)
            let rejected = try ArchiveReader(file: URL(fileURLWithPath: data.path.string))
                .extractContents(to: URL(fileURLWithPath: root.string))
            #else
            let rejected: [String] = []
            #endif
            guard rejected.isEmpty else {
                throw AssembleLinuxSysrootFailure.rejectedEntries(package, rejected)
            }
            try files.remove(unpacked)
        }
        try files.remove(staging)
        for excluded in sanitizedSDKPackageExclusions {
            try files.remove(root.appending(excluded))
        }
        try relativizeAbsoluteSymbolicLinks(files: files)
        for directory in ["lib", "lib64"]
        where try files.metadataWithoutFollowingSymlinks(for: root.appending(directory)) == nil
            && files.metadataWithoutFollowingSymlinks(
                for: root.appending("usr/\(directory)")) != nil
        {
            try files.replaceSymlink(at: root.appending(directory), target: "usr/\(directory)")
        }
    }

    /// Packages link into the filesystem they install into; inside a sysroot
    /// such a link must resolve beneath the sysroot. Links into `/etc` name
    /// host configuration no compiler reads, so they are dropped.
    private func relativizeAbsoluteSymbolicLinks(files: ActionFileSystem) throws {
        for entry in try files.listRecursively(root)
        where entry.metadata.type == .symbolicLink {
            let target = try files.readSymbolicLink(entry.path)
            guard target.hasPrefix("/") else { continue }
            if target == "/etc" || target.hasPrefix("/etc/") {
                try files.remove(entry.path)
                continue
            }
            let depth = FilePath(entry.relativePath).removingLastComponent().components.count
            try files.replaceSymlink(
                at: entry.path,
                target: String(repeating: "../", count: depth) + target.dropFirst())
        }
    }
}

/// Contents a compiler sysroot must not carry: manual pages, and the
/// case-colliding netfilter interfaces Nucleus does not expose.
private let sanitizedSDKPackageExclusions: [String] =
    [
        "usr/share/man"
    ]
    + [
        "CONNMARK", "connmark", "DSCP", "dscp", "MARK", "mark", "RATEEST", "rateest",
        "TCPMSS", "tcpmss",
    ].map { "usr/include/linux/netfilter/xt_\($0).h" }
    + [
        "ECN", "ecn", "TTL", "ttl",
    ].map { "usr/include/linux/netfilter_ipv4/ipt_\($0).h" }
    + [
        "HL", "hl",
    ].map { "usr/include/linux/netfilter_ipv6/ip6t_\($0).h" }

private enum AssembleLinuxSysrootFailure: Error, CustomStringConvertible {
    case invalidPackage(FilePath)
    case rejectedEntries(FilePath, [String])
    case unsupportedRole

    var description: String {
        switch self {
        case .unsupportedRole:
            "the Linux target sysroot is assembled only on the macos-arm64 build role"
        case .invalidPackage(let path):
            "not a Debian package: \(path)"
        case .rejectedEntries(let path, let entries):
            "\(path) has entries that would leave the sysroot: "
                + entries.prefix(5).joined(separator: ", ")
        }
    }
}

private struct AssembleSwiftTargetSDKsAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let candidate: FilePath
        let hostArchive: FilePath
        let androidArchive: FilePath
        let ndkRoot: FilePath
        let snapshot: String
        let linuxBundleID: String
        let androidBundleID: String
        let pkgConfigDirectory: FilePath
        let targets: [SwiftSDKAssemblyTarget]
        let linuxManifest: [UInt8]
        let linuxMetadata: [UInt8]

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: candidate)
            encoder.append(path: hostArchive)
            encoder.append(path: androidArchive)
            encoder.append(path: ndkRoot)
            encoder.append(snapshot)
            encoder.append(linuxBundleID)
            encoder.append(androidBundleID)
            encoder.appendSequence(targets) { targetEncoder, target in
                targetEncoder.append(target.architecture)
                targetEncoder.append(target.gnuArchitecture)
                targetEncoder.append(target.triple)
                targetEncoder.append(path: target.toolchain)
                targetEncoder.append(path: target.sysroot)
            }
            encoder.append(bytes: linuxManifest)
            encoder.append(bytes: linuxMetadata)
            encoder.append(bytes: AssembleSwiftTargetSDKsAction.linuxToolset)
            encoder.append(path: pkgConfigDirectory)
        }
    }

    static let kind: ActionKind = "swift-sdk.assemble-target-sdks"

    let candidate: FilePath
    let hostArchive: FilePath
    let androidArchive: FilePath
    let ndkRoot: FilePath
    let snapshot: String
    let linuxBundleID: String
    let androidBundleID: String
    let pkgConfigDirectory: FilePath
    let targets: [SwiftSDKAssemblyTarget]
    let linuxManifest: [UInt8]
    let linuxMetadata: [UInt8]
    let environment: [String: String]

    var identity: Identity {
        Identity(
            candidate: candidate,
            hostArchive: hostArchive,
            androidArchive: androidArchive,
            ndkRoot: ndkRoot,
            snapshot: snapshot,
            linuxBundleID: linuxBundleID,
            androidBundleID: androidBundleID,
            pkgConfigDirectory: pkgConfigDirectory,
            targets: targets,
            linuxManifest: linuxManifest,
            linuxMetadata: linuxMetadata)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "pkgutil",
                    executable: .path(FilePath("/usr/sbin/pkgutil")),
                    role: .operational),
                ActionToolRequirement(
                    "ditto",
                    executable: .path(FilePath("/usr/bin/ditto")),
                    role: .operational),
                ActionToolRequirement(
                    "tar",
                    executable: .path(FilePath("/usr/bin/tar")),
                    role: .operational),
                ActionToolRequirement(
                    "android-sdk-setup",
                    executable: .taskOutput(androidSetupScript),
                    role: .operational),
            ],
            effects: [
                ActionEffect(.read, scope: .input(hostArchive)),
                ActionEffect(.read, scope: .input(androidArchive)),
                ActionEffect(.read, scope: .input(ndkRoot)),
                ActionEffect(.read, scope: .input(pkgConfigDirectory)),
                ActionEffect(.readWrite, scope: .output(candidate)),
            ]
                + targets.flatMap {
                    [
                        ActionEffect(.read, scope: .input($0.toolchain)),
                        ActionEffect(.read, scope: .input($0.sysroot)),
                    ]
                },
            executionPlatform: .macOSARM64Native)
    }

    /// The toolset every Linux target variant names. LLD links, because GNU
    /// ld drops `SHF_GNU_RETAIN` from the relocatable links SwiftPM makes and
    /// the final link's section garbage collection then discards Swift runtime
    /// metadata; C++ links the distribution's libstdc++. That is a link
    /// option: a compile option would reach every C++ compilation, where it
    /// is unused, and fail the targets that treat warnings as errors.
    static var linuxToolset: [UInt8] {
        Array(
            """
            {
              "linker" : {
                "extraCLIOptions" : [
                  "-lstdc++"
                ]
              },
              "schemaVersion" : "1.0",
              "swiftCompiler" : {
                "extraCLIOptions" : [
                  "-Xlinker",
                  "-R/usr/lib/swift/linux/",
                  "-use-ld=lld"
                ]
              }
            }

            """.utf8)
    }

    private var sdkRoot: FilePath { candidate.appending("swift-sdks") }
    private var linuxBundle: String { "\(linuxBundleID).artifactbundle" }
    private var androidBundle: String { "\(androidBundleID).artifactbundle" }
    private var androidSetupScript: FilePath {
        sdkRoot.appending("\(androidBundle)/swift-android/scripts/setup-android-sdk.sh")
    }

    func execute(in context: ActionContext) async throws {
        let expandedHost = candidate.appending("host-package")
        let hostPayload = expandedHost.appending(
            "\(snapshot)-osx-package.pkg/Payload")
        let expandedHostPayload = candidate.appending("host-payload")
        let hostToolchain = candidate.appending("toolchain")
        let finalLinuxBundle = sdkRoot.appending(linuxBundle)
        let finalLinuxSDK = finalLinuxBundle.appending("swift-linux")

        try context.files.remove(candidate)
        try context.files.createDirectory(candidate)
        try await run(
            executable: .path(FilePath("/usr/sbin/pkgutil")),
            arguments: ["--expand", hostArchive.string, expandedHost.string],
            workingDirectory: candidate,
            context: context)
        try context.files.createDirectory(expandedHostPayload)
        try await run(
            executable: .path(FilePath("/usr/bin/ditto")),
            arguments: ["--noacl", "-x", hostPayload.string, expandedHostPayload.string],
            workingDirectory: candidate,
            context: context)
        try context.files.createDirectory(hostToolchain)
        try await run(
            executable: .path(FilePath("/usr/bin/ditto")),
            arguments: [
                "--noacl",
                expandedHostPayload.appending("usr").string,
                hostToolchain.appending("usr").string,
            ],
            workingDirectory: candidate,
            context: context)
        try context.files.createDirectory(sdkRoot)
        try context.files.createDirectory(finalLinuxSDK)

        for target in targets {
            let finalTripleRoot = finalLinuxSDK.appending(target.triple)
            let finalTargetRoot = finalTripleRoot.appending(
                NucleusLinuxABI.sdkDirectoryName)
            try context.files.createDirectory(finalTripleRoot)
            // The sysroot first, then the toolchain's target half merged over
            // its `usr`: the Swift runtime, its resource directories, and the
            // toolchain's headers.
            for (source, destination) in [
                (target.sysroot, finalTargetRoot),
                (target.toolchain.appending("usr"), finalTargetRoot.appending("usr")),
            ] {
                try await run(
                    executable: .path(FilePath("/usr/bin/ditto")),
                    arguments: ["--noacl", source.string, destination.string],
                    workingDirectory: candidate,
                    context: context)
            }
            try context.files.write(
                Self.linuxToolset, to: finalTripleRoot.appending("toolset.json"))
            // These `.pc` files are the only staged content read from the
            // checkout, which carries an inheritable entry denying the builder
            // write and delete. Carried onto the copy, that entry leaves the
            // builder owning a file in its own store that it is denied
            // permission to remove, which strands the candidate and fails every
            // later assembly.
            //
            // `ditto --noacl` does not prevent it: the flag suppresses
            // inherited entries, while an entry already materialized on a
            // source file is copied regardless. `copy` is the primitive that
            // does, and it exists for this -- `COPYFILE_DATA | COPYFILE_STAT`
            // carries contents, mode, and timestamps without the source's
            // access-control list.
            let stagedPkgConfig = finalTargetRoot.appending("usr/share/pkgconfig")
            try context.files.createDirectory(stagedPkgConfig)
            for entry in try context.files.listDirectory(pkgConfigDirectory) {
                guard let name = entry.path.lastComponent else { continue }
                try context.files.copy(
                    from: entry.path,
                    to: stagedPkgConfig.appending(name.string))
            }
            try context.files.write(
                try linuxTripleSwiftSDKMetadata(
                    triple: target.triple,
                    gnuArchitecture: target.gnuArchitecture),
                to: finalTripleRoot.appending("swift-sdk.json"))
        }

        try context.files.write(
            linuxManifest,
            to: finalLinuxBundle.appending("info.json"))
        try context.files.write(
            linuxMetadata,
            to: finalLinuxSDK.appending("swift-sdk.json"))
        try await run(
            executable: .path(FilePath("/usr/bin/tar")),
            arguments: ["-xzf", androidArchive.string, "-C", sdkRoot.string],
            workingDirectory: candidate,
            context: context)
        try await run(
            executable: .taskOutput(androidSetupScript),
            arguments: [],
            workingDirectory: sdkRoot,
            context: context)
        try context.files.write(
            Array(snapshot.utf8),
            to: candidate.appending(".nucleus-target-sdk-generation"))
    }

    private func run(
        executable: CommandSpec.Executable,
        arguments: [String],
        workingDirectory: FilePath,
        context: ActionContext
    ) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: executable,
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment,
                output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Swift SDK assembly failed")
        }
    }
}

private struct ValidateSwiftTargetSDKConsumerAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let hostSwift: FilePath
        let hostToolset: FilePath
        let hostToolsetBytes: [UInt8]
        let sdkRoot: FilePath
        let scratch: FilePath
        let fixture: FilePath
        let ndkRoot: FilePath
        let sdk: String
        let triple: String
        let executable: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: hostSwift)
            encoder.append(path: hostToolset)
            encoder.append(bytes: hostToolsetBytes)
            encoder.append(path: sdkRoot)
            encoder.append(path: scratch)
            encoder.append(path: fixture)
            encoder.append(path: ndkRoot)
            encoder.append(sdk)
            encoder.append(triple)
            encoder.append(path: executable)
        }
    }

    static let kind: ActionKind = "swift-sdk.validate-target-sdk-consumer"

    let hostSwift: FilePath
    let hostToolset: FilePath
    let hostToolsetBytes: [UInt8]
    let sdkRoot: FilePath
    let scratch: FilePath
    let fixture: FilePath
    let ndkRoot: FilePath
    let sdk: String
    let triple: String
    let executable: FilePath
    let environment: [String: String]

    var identity: Identity {
        Identity(
            hostSwift: hostSwift,
            hostToolset: hostToolset,
            hostToolsetBytes: hostToolsetBytes,
            sdkRoot: sdkRoot,
            scratch: scratch,
            fixture: fixture,
            ndkRoot: ndkRoot,
            sdk: sdk,
            triple: triple,
            executable: executable)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "host-swift",
                    executable: .taskOutput(hostSwift),
                    role: .operational)
            ],
            effects: [
                ActionEffect(.read, scope: .input(hostSwift)),
                ActionEffect(.read, scope: .input(sdkRoot)),
                ActionEffect(.read, scope: .checkout(fixture)),
                ActionEffect(.read, scope: .input(ndkRoot)),
                ActionEffect(.readWrite, scope: .output(scratch)),
                ActionEffect(
                    .readWrite,
                    scope: .output(executable.removingLastComponent())),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        try context.files.createDirectory(scratch)
        try context.files.write(hostToolsetBytes, to: hostToolset)
        let buildArguments = [
            "--package-path", fixture.string,
            "--scratch-path", scratch.string,
            "--swift-sdks-path", sdkRoot.string,
            "--swift-sdk", sdk,
            "--triple", triple,
            "--toolset", hostToolset.string,
            "--build-system", "swiftbuild",
        ]
        try await run(
            executable: .taskOutput(hostSwift),
            arguments: ["build"] + buildArguments,
            workingDirectory: fixture,
            context: context)
        let binPath = try await queryBinPath(
            arguments: buildArguments,
            scratch: scratch,
            context: context)
        try context.files.createDirectory(executable.removingLastComponent())
        try context.files.copy(from: binPath.appending("hello"), to: executable)
    }

    private func run(
        executable: CommandSpec.Executable,
        arguments: [String],
        workingDirectory: FilePath,
        context: ActionContext
    ) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: executable,
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment,
                output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Swift SDK validation failed")
        }
    }

    private func queryBinPath(
        arguments: [String],
        scratch: FilePath,
        context: ActionContext
    ) async throws -> FilePath {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .taskOutput(hostSwift),
                arguments: ["build", "--show-bin-path"] + arguments,
                workingDirectory: fixture,
                environment: environment,
                output: .captured(limit: 64 * 1_024)))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Swift SDK validation failed")
        }
        let value = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = FilePath(value).lexicallyNormalized()
        guard !value.isEmpty, path.isAbsolute, path.isContained(in: scratch)
        else {
            throw SwiftSDKValidationFailure.invalidBinPath(value)
        }
        return path
    }
}

private enum SwiftSDKValidationFailure: Error {
    case invalidBinPath(String)
}
