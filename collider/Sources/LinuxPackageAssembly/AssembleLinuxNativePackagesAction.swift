import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageContracts
import SystemPackage

package struct LinuxNativePackagePublication: Hashable, Sendable {
    package let architecture: PlatformArchitecture
    package let sourceSnapshot: FilePath
    package let runtimeArtifactRoot: FilePath
    package let canonicalPayloadRoot: FilePath?
    package let adapterRoot: FilePath?
    package let outputRoot: FilePath
    package let assemblerExecutable: FilePath
    package let hostEnvironmentID: FilePath
    package let producingTask: TaskID
    package let producerRunner: RunnerPlatform
    package let environment: [String: String]

    package init(
        architecture: PlatformArchitecture,
        sourceSnapshot: FilePath,
        runtimeArtifactRoot: FilePath,
        canonicalPayloadRoot: FilePath? = nil,
        adapterRoot: FilePath? = nil,
        outputRoot: FilePath,
        assemblerExecutable: FilePath,
        hostEnvironmentID: FilePath,
        producingTask: TaskID,
        producerRunner: RunnerPlatform,
        environment: [String: String]
    ) {
        self.architecture = architecture
        self.sourceSnapshot = sourceSnapshot
        self.runtimeArtifactRoot = runtimeArtifactRoot
        self.canonicalPayloadRoot = canonicalPayloadRoot
        self.adapterRoot = adapterRoot
        self.outputRoot = outputRoot
        self.assemblerExecutable = assemblerExecutable
        self.hostEnvironmentID = hostEnvironmentID
        self.producingTask = producingTask
        self.producerRunner = producerRunner
        self.environment = environment
    }
}

package struct AssembleLinuxNativePackagesAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let publication: LinuxNativePackagePublication

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(publication.architecture.rawValue)
            encoder.append(path: publication.sourceSnapshot)
            encoder.append(path: publication.runtimeArtifactRoot)
            if let canonicalPayloadRoot = publication.canonicalPayloadRoot {
                encoder.append(path: canonicalPayloadRoot)
            }
            if let adapterRoot = publication.adapterRoot {
                encoder.append(path: adapterRoot)
            }
            encoder.append(path: publication.outputRoot)
            encoder.append(path: publication.assemblerExecutable)
            encoder.append(path: publication.hostEnvironmentID)
            encoder.append(publication.producingTask.rawValue)
            encoder.append(publication.producerRunner.operatingSystem.rawValue)
            encoder.append(publication.producerRunner.architecture.rawValue)
        }
    }

    package static let kind: ActionKind = "linux.assemble-native-packages"

    let publication: LinuxNativePackagePublication

    package init(publication: LinuxNativePackagePublication) {
        self.publication = publication
    }

    package var identity: Identity { Identity(publication: publication) }
    package var environment: [String: String] { publication.environment }

    package var requirements: ActionRequirements {
        var effects = [
            ActionEffect(.read, scope: .input(publication.sourceSnapshot)),
            ActionEffect(
                .read,
                scope: .input(publication.runtimeArtifactRoot)),
        ]
        if let canonicalPayloadRoot = publication.canonicalPayloadRoot {
            effects.append(
                ActionEffect(.read, scope: .input(canonicalPayloadRoot)))
        }
        if let adapterRoot = publication.adapterRoot {
            effects.append(ActionEffect(.read, scope: .input(adapterRoot)))
        }
        effects += [
            ActionEffect(
                .read,
                scope: .input(publication.assemblerExecutable)),
            ActionEffect(.read, scope: .input(publication.hostEnvironmentID)),
            ActionEffect(
                .readWrite,
                scope: .publication(publication.outputRoot)),
        ]
        return ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "bash", executable: .named("bash"), role: .operational),
                ActionToolRequirement(
                    "cp", executable: .named("cp"), role: .semantic),
                ActionToolRequirement(
                    "dpkg-deb", executable: .named("dpkg-deb"), role: .semantic),
                ActionToolRequirement(
                    "gzip", executable: .named("gzip"), role: .semantic),
                ActionToolRequirement(
                    "pacman", executable: .named("pacman"), role: .semantic),
                ActionToolRequirement(
                    "rpm", executable: .named("rpm"), role: .semantic),
                ActionToolRequirement(
                    "rpmbuild", executable: .named("rpmbuild"), role: .semantic),
                ActionToolRequirement(
                    "tar", executable: .named("tar"), role: .semantic),
                ActionToolRequirement(
                    "zstd", executable: .named("zstd"), role: .semantic),
            ],
            effects: effects,
            executionPlatform: .linuxBuild,
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: publication.architecture,
                abi: "glibc"))
    }

    package func execute(in context: ActionContext) async throws {
        let stageRecorder = LinuxNativePackageStageRecorder()
        let runtimePublication = try activeRuntimePublication(files: context.files)
        let producerTrustDomain = try producerTrustDomain()
        let source = try JSONDecoder().decode(
            ProductArtifactSourceSnapshot.self,
            from: Data(context.files.read(publication.sourceSnapshot)))
        let toolchainIdentity = try context.files.digest(
            file: publication.assemblerExecutable)
        let hostEnvironmentIdentity = try context.files.digest(
            file: publication.hostEnvironmentID)

        let generations = publication.outputRoot.appending("generations")
        let candidate = generations.appending(".candidate")
        try context.files.createDirectory(generations)
        try context.files.remove(candidate)
        try context.files.createDirectory(candidate)
        var published = false
        defer {
            if !published { try? context.files.remove(candidate) }
        }

        let archives = candidate.appending("packages")
        let manifests = candidate.appending("manifests")
        let productPayloads = candidate.appending("product-payloads")
        let staging = candidate.appending(".staging")
        for directory in [archives, manifests, productPayloads, staging] {
            try context.files.createDirectory(directory)
        }
        var canonicalPayloads: [LinuxNativePackageName: (FilePath, UInt64)] = [:]
        if publication.adapterRoot != nil {
            // Independently validated adapter publications supply the archives.
        } else if let externalRoot = publication.canonicalPayloadRoot {
            for package in LinuxNativePackageName.allCases {
                let publicationRoot = externalRoot.appending(package.rawValue)
                try validateLinuxNativePackagePayloadPublication(
                    publicationRoot,
                    package: package,
                    files: context.files)
                let target = try context.files.readSymbolicLink(
                    publicationRoot.appending("current"))
                let root = publicationRoot.appending(target)
                canonicalPayloads[package] = (
                    root,
                    try linuxNativePackageLogicalByteCount(
                        at: root,
                        files: context.files)
                )
            }
        } else {
            let payloadRoot = staging.appending("payloads")
            try context.files.createDirectory(payloadRoot)
            let canonicalRuntime = try runtimeManifest(.debian, files: context.files)
            try validateRuntimePackageInput(
                canonicalRuntime,
                activeGeneration: runtimePublication.generation,
                activeDigest: runtimePublication.digest)
            let canonicalCohort = try LinuxNativePackageCohortContract(
                runtime: canonicalRuntime,
                architecture: publication.architecture)
            for package in canonicalCohort.manifest.packages {
                let root = payloadRoot.appending(package.name.rawValue)
                let materializationStart = ContinuousClock().now
                try materialize(
                    package: package,
                    cohort: canonicalCohort.manifest,
                    runtimeManifest: canonicalRuntime,
                    runtimePayload: runtimePublication.payload,
                    root: root,
                    files: context.files)
                let byteCount = try linuxNativePackageLogicalByteCount(
                    at: root,
                    files: context.files)
                let duration = elapsedNanoseconds(since: materializationStart)
                stageRecorder.record(
                    .payloadMaterialization,
                    durationNanoseconds: duration,
                    inputByteCount: byteCount,
                    outputByteCount: byteCount)
                stageRecorder.record(
                    .payloadMaterialization,
                    package: package.name,
                    durationNanoseconds: duration,
                    inputByteCount: byteCount,
                    outputByteCount: byteCount)
                canonicalPayloads[package.name] = (root, byteCount)
            }
        }
        var products: [LinuxNativePackageCohortPublication.Product] = []
        for family in LinuxDistributionFamily.allCases {
            let runtime = try runtimeManifest(family, files: context.files)
            try validateRuntimePackageInput(
                runtime,
                activeGeneration: runtimePublication.generation,
                activeDigest: runtimePublication.digest)
            let cohort = try LinuxNativePackageCohortContract(
                runtime: runtime,
                architecture: publication.architecture)
            let familyRoot = staging.appending(family.rawValue)
            try context.files.createDirectory(familyRoot)
            var familyProducts: [LinuxNativePackageCohortPublication.Product] = []
            for package in cohort.manifest.packages {
                let archive = archives.appending(
                    nativeArchiveName(package))
                let archiveByteCount: UInt64
                if let adapterRoot = publication.adapterRoot {
                    let adapterPublication = adapterRoot.appending(
                        "\(family.rawValue)/\(package.name.rawValue)")
                    try validateLinuxNativePackageAdapterPublication(
                        adapterPublication,
                        family: family,
                        package: package.name,
                        files: context.files)
                    let target = try context.files.readSymbolicLink(
                        adapterPublication.appending("current"))
                    let generation = adapterPublication.appending(target)
                    let adapterManifest: LinuxNativePackageManifest = try decodeJSON(
                        context.files.read(generation.appending("package.json")))
                    guard adapterManifest == package else {
                        throw LinuxNativePackageAssemblyFailure(
                            "package adapter manifest does not match its cohort")
                    }
                    try context.files.copy(
                        from: generation.appending(nativeArchiveName(package)),
                        to: archive)
                    archiveByteCount = try linuxNativePackageLogicalByteCount(
                        at: archive,
                        files: context.files)
                } else {
                    guard let canonicalPayload = canonicalPayloads[package.name] else {
                        throw LinuxNativePackageAssemblyFailure(
                            "canonical package payload is missing: "
                                + package.name.rawValue)
                    }
                    let root = familyRoot.appending(package.name.rawValue)
                    let viewStart = ContinuousClock().now
                    try await requireSuccess(
                        .named("cp"),
                        ["-al", canonicalPayload.0.string, root.string],
                        environment: reproducibleEnvironment,
                        context: context)
                    try validateMaterializedRoot(
                        package,
                        root: root,
                        files: context.files)
                    let materializedByteCount =
                        try linuxNativePackageLogicalByteCount(
                            at: root,
                            files: context.files)
                    guard materializedByteCount == canonicalPayload.1 else {
                        throw LinuxNativePackageAssemblyFailure(
                            "package family view changed logical payload size: "
                                + package.name.rawValue)
                    }
                    stageRecorder.record(
                        .familyViewConstruction,
                        package: package.name,
                        family: package.family,
                        durationNanoseconds: elapsedNanoseconds(since: viewStart),
                        inputByteCount: materializedByteCount,
                        outputByteCount: materializedByteCount)
                    let assemblyStart = ContinuousClock().now
                    try await Self.assemble(
                        package: package,
                        root: root,
                        archive: archive,
                        workRoot: familyRoot,
                        assemblerIdentity: toolchainIdentity,
                        stageRecorder: stageRecorder,
                        context: context)
                    archiveByteCount = try linuxNativePackageLogicalByteCount(
                        at: archive,
                        files: context.files)
                    let assemblyDuration = elapsedNanoseconds(since: assemblyStart)
                    stageRecorder.record(
                        package.family.assemblyStage,
                        durationNanoseconds: assemblyDuration,
                        inputByteCount: materializedByteCount,
                        outputByteCount: archiveByteCount)
                    stageRecorder.record(
                        .assembly,
                        package: package.name,
                        family: package.family,
                        durationNanoseconds: assemblyDuration,
                        inputByteCount: materializedByteCount,
                        outputByteCount: archiveByteCount)
                    let validationStart = ContinuousClock().now
                    try await Self.validate(
                        package: package,
                        archive: archive,
                        scratchRoot: publication.outputRoot,
                        context: context)
                    let validationDuration = elapsedNanoseconds(
                        since: validationStart)
                    stageRecorder.record(
                        package.family.validationStage,
                        durationNanoseconds: validationDuration,
                        inputByteCount: archiveByteCount,
                        outputByteCount: 0)
                    stageRecorder.record(
                        .validation,
                        package: package.name,
                        family: package.family,
                        durationNanoseconds: validationDuration,
                        inputByteCount: archiveByteCount,
                        outputByteCount: 0)
                }
                let productPayload = familyRoot.appending(
                    ".product-\(package.name.rawValue)")
                try context.files.createDirectory(productPayload)
                try context.files.write(
                    try encodedJSON(package),
                    to: productPayload.appending("package.json"))
                let productPayloadByteCount = try linuxNativePackageLogicalByteCount(
                    at: productPayload,
                    files: context.files)
                let envelopeStart = ContinuousClock().now
                let envelope = try ProductArtifactBuilder.createEnvelope(
                    payloadRoot: productPayload,
                    archive: archive,
                    sourceClosure: source.closure,
                    submoduleClosures: source.submoduleClosures,
                    producingTask: publication.producingTask,
                    runnerPlatform: publication.producerRunner,
                    executionPlatform: .linuxBuild,
                    artifactTarget: ArtifactTarget(
                        operatingSystem: .linux,
                        architecture: publication.architecture,
                        abi: "glibc"),
                    toolchainIdentity: toolchainIdentity,
                    nativeSDKIdentities: [
                        ProductArtifactNamedIdentity(
                            name: "runtime-payload",
                            digest: cohort.manifest.runtimeArtifactDigest)
                    ],
                    hostEnvironmentIdentity: hostEnvironmentIdentity,
                    buildConfiguration: .release,
                    semanticBuildArguments: [
                        "family=\(family.rawValue)",
                        "package=\(package.name.rawValue)",
                        "version=\(package.version)",
                    ],
                    targetFilesystemRoots: [FilePath("/opt/nucleus")],
                    executables: [],
                    producerTrustDomain: producerTrustDomain,
                    requiredQualificationRoles: [.bundleIntegrity],
                    provenance: source.provenance)
                let envelopeBytes = try encodedJSON(envelope)
                stageRecorder.record(
                    .productEnvelopeConstruction,
                    durationNanoseconds: elapsedNanoseconds(since: envelopeStart),
                    inputByteCount: productPayloadByteCount &+ archiveByteCount,
                    outputByteCount: UInt64(envelopeBytes.count))
                stageRecorder.record(
                    .productEnvelopeConstruction,
                    package: package.name,
                    family: package.family,
                    durationNanoseconds: elapsedNanoseconds(since: envelopeStart),
                    inputByteCount: productPayloadByteCount &+ archiveByteCount,
                    outputByteCount: UInt64(envelopeBytes.count))
                try context.files.write(
                    envelopeBytes,
                    to: manifests.appending(
                        "\(package.name.rawValue)-\(family.rawValue).product.json"))
                try context.files.move(
                    from: productPayload,
                    to: productPayloads.appending(
                        envelope.identity.rawValue.hexadecimal))
                let product = LinuxNativePackageCohortPublication.Product(
                    family: family,
                    package: package.name,
                    archive: "packages/\(archive.lastComponent!.string)",
                    archiveDigest: envelope.manifest.archiveDigest,
                    productArtifact: envelope.identity)
                products.append(product)
                familyProducts.append(product)
            }
            let cohortProduct = try await assembleCohort(
                cohort: cohort.manifest,
                products: familyProducts,
                candidate: candidate,
                staging: familyRoot,
                source: source,
                toolchainIdentity: toolchainIdentity,
                hostEnvironmentIdentity: hostEnvironmentIdentity,
                producerTrustDomain: producerTrustDomain,
                stageRecorder: stageRecorder,
                context: context)
            products.append(cohortProduct)
            try context.files.write(
                try encodedJSON(cohort.manifest),
                to: manifests.appending("\(family.rawValue)-cohort.json"))
        }
        try context.files.remove(staging)
        let publicationManifest = LinuxNativePackageCohortPublication(
            architecture: publication.architecture,
            products: products.sorted {
                $0.archive.utf8.lexicographicallyPrecedes($1.archive.utf8)
            })
        try context.files.write(
            try encodedJSON(publicationManifest),
            to: candidate.appending("linux-native-package-cohort.json"))
        let generationInputByteCount = try linuxNativePackageLogicalByteCount(
            at: candidate,
            files: context.files)
        let digest = try context.files.digest(tree: candidate)
        let generation = generations.appending("sha256-\(digest.hexadecimal)")
        let publicationStart = ContinuousClock().now
        try context.files.publishGeneration(
            candidate: candidate,
            generation: generation,
            active: publication.outputRoot.appending("current"))
        let generationOutputByteCount = try linuxNativePackageLogicalByteCount(
            at: generation,
            files: context.files)
        stageRecorder.record(
            .generationPublication,
            durationNanoseconds: elapsedNanoseconds(since: publicationStart),
            inputByteCount: generationInputByteCount,
            outputByteCount: generationOutputByteCount)
        for observation in stageRecorder.observations {
            context.observations.record(observation)
        }
        published = true
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        try validateLinuxNativePackagePublication(
            architecture: publication.architecture,
            outputRoot: publication.outputRoot,
            files: files)
    }

    struct ActiveRuntimePublication {
        let payload: FilePath
        let generation: String
        let digest: ArtifactDigest
    }

    func activeRuntimePublication(files: ActionFileSystem) throws
        -> ActiveRuntimePublication
    {
        let current = publication.runtimeArtifactRoot.appending("current")
        guard
            try files.metadataWithoutFollowingSymlinks(for: current)?.type
                == .symbolicLink
        else {
            throw LinuxNativePackageAssemblyFailure(
                "runtime artifact publication is missing")
        }
        let target = try files.readSymbolicLink(current)
        guard
            target.range(
                of: #"^generations/[0-9a-f]{24}$"#,
                options: .regularExpression) != nil,
            let generation = FilePath(target).lastComponent?.string
        else {
            throw LinuxNativePackageAssemblyFailure(
                "runtime artifact publication has an invalid target")
        }
        let payload = publication.runtimeArtifactRoot.appending(target)
        let digest = try files.digest(tree: payload)
        guard generation == String(digest.hexadecimal.prefix(24)) else {
            throw LinuxNativePackageAssemblyFailure(
                "runtime artifact generation does not match its contents")
        }
        return ActiveRuntimePublication(
            payload: payload,
            generation: generation,
            digest: digest)
    }

    func runtimeManifest(
        _ family: LinuxDistributionFamily,
        files: ActionFileSystem
    ) throws -> LinuxDistributionPackageManifest {
        let path = publication.runtimeArtifactRoot.appending(
            "package-manifests/current/\(family.rawValue).json")
        let manifest: LinuxDistributionPackageManifest = try decodeJSON(
            files.read(path))
        guard manifest.family == family else {
            throw LinuxNativePackageAssemblyFailure(
                "runtime package manifest family does not match its path")
        }
        return manifest
    }

    func producerTrustDomain() throws
        -> ProductArtifactProducerTrustDomain
    {
        guard let value = environment["NUCLEUS_PRODUCT_PRODUCER_TRUST_DOMAIN"] else {
            return .localDeveloper
        }
        guard let domain = ProductArtifactProducerTrustDomain(rawValue: value) else {
            throw LinuxNativePackageAssemblyFailure(
                "unknown product producer trust domain: \(value)")
        }
        return domain
    }
}

extension AssembleLinuxNativePackagesAction {
    func assembleCohort(
        cohort: LinuxNativePackageCohortManifest,
        products: [LinuxNativePackageCohortPublication.Product],
        candidate: FilePath,
        staging: FilePath,
        source: ProductArtifactSourceSnapshot,
        toolchainIdentity: ArtifactDigest,
        hostEnvironmentIdentity: ArtifactDigest,
        producerTrustDomain: ProductArtifactProducerTrustDomain,
        stageRecorder: LinuxNativePackageStageRecorder,
        context: ActionContext
    ) async throws -> LinuxNativePackageCohortPublication.Product {
        let payload = staging.appending("cohort-payload")
        try context.files.createDirectory(payload.appending("manifests"))
        for product in products {
            let package = product.package!
            let manifestName =
                "\(package.rawValue)-\(cohort.family.rawValue).product.json"
            try context.files.copy(
                from: candidate.appending("manifests/\(manifestName)"),
                to: payload.appending("manifests/\(manifestName)"))
        }
        try context.files.write(
            try encodedJSON(cohort),
            to: payload.appending("cohort.json"))
        try context.files.write(
            try encodedJSON(products),
            to: payload.appending("products.json"))
        let payloadByteCount = try linuxNativePackageLogicalByteCount(
            at: payload,
            files: context.files)
        let archive = candidate.appending(
            "packages/nucleus-cohort-\(cohort.canonicalVersion)-"
                + "\(cohort.architecture.rawValue)-\(cohort.family.rawValue).tar.zst")
        let assemblyStart = ContinuousClock().now
        try await requireSuccess(
            .named("tar"),
            [
                "--zstd", "--sort=name", "--mtime=@0", "--owner=0", "--group=0",
                "--numeric-owner", "--format=posix",
                "--pax-option=delete=atime,delete=ctime", "-cf", archive.string, ".",
            ],
            workingDirectory: payload,
            environment: reproducibleEnvironment,
            context: context)
        let archiveByteCount = try linuxNativePackageLogicalByteCount(
            at: archive,
            files: context.files)
        stageRecorder.record(
            cohort.family.assemblyStage,
            durationNanoseconds: elapsedNanoseconds(since: assemblyStart),
            inputByteCount: payloadByteCount,
            outputByteCount: archiveByteCount)
        let envelopeStart = ContinuousClock().now
        let envelope = try ProductArtifactBuilder.createEnvelope(
            payloadRoot: payload,
            archive: archive,
            sourceClosure: source.closure,
            submoduleClosures: source.submoduleClosures,
            producingTask: publication.producingTask,
            runnerPlatform: publication.producerRunner,
            executionPlatform: .linuxBuild,
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: publication.architecture,
                abi: "glibc"),
            toolchainIdentity: toolchainIdentity,
            nativeSDKIdentities: [
                ProductArtifactNamedIdentity(
                    name: "runtime-payload",
                    digest: cohort.runtimeArtifactDigest)
            ],
            hostEnvironmentIdentity: hostEnvironmentIdentity,
            buildConfiguration: .release,
            semanticBuildArguments: [
                "family=\(cohort.family.rawValue)", "cohort=\(cohort.canonicalVersion)",
            ],
            executables: [],
            producerTrustDomain: producerTrustDomain,
            requiredQualificationRoles: [
                .bundleIntegrity, .nativeLinuxKernel, .physicalDRM, .physicalGPU,
                .release,
            ],
            provenance: source.provenance)
        let envelopeBytes = try encodedJSON(envelope)
        stageRecorder.record(
            .productEnvelopeConstruction,
            durationNanoseconds: elapsedNanoseconds(since: envelopeStart),
            inputByteCount: payloadByteCount &+ archiveByteCount,
            outputByteCount: UInt64(envelopeBytes.count))
        try context.files.write(
            envelopeBytes,
            to: candidate.appending(
                "manifests/\(cohort.family.rawValue)-cohort.product.json"))
        try context.files.move(
            from: payload,
            to: candidate.appending("product-payloads").appending(
                envelope.identity.rawValue.hexadecimal))
        return LinuxNativePackageCohortPublication.Product(
            family: cohort.family,
            package: nil,
            archive: "packages/\(archive.lastComponent!.string)",
            archiveDigest: envelope.manifest.archiveDigest,
            productArtifact: envelope.identity)
    }
}
