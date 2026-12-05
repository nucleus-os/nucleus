import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import SystemPackage
import Testing

@Test func packageQualificationResolvesWithoutProducerFiles() throws {
    let fixture = try PackageQualificationFixture()
    defer { fixture.remove() }
    try FileManager.default.removeItem(at: fixture.producer)
    for family in LinuxDistributionFamily.allCases {
        let resolved = try fixture.receipt.resolve(
            family: family, architecture: .arm64, store: fixture.store)
        #expect(resolved.packages.count == LinuxNativePackageName.allCases.count)
        #expect(
            resolved.packages.allSatisfy { $0.archive.string.hasPrefix(fixture.store.root.string) })
    }
}

@Test func packageQualificationRejectsCorruptStoredArchive() throws {
    let fixture = try PackageQualificationFixture()
    defer { fixture.remove() }
    let resolved = try fixture.receipt.resolve(
        family: .debian, architecture: .arm64, store: fixture.store)
    try Data("substitution".utf8).write(
        to: URL(fileURLWithPath: resolved.packages[0].archive.string))
    #expect(throws: (any Error).self) {
        try fixture.receipt.resolve(family: .debian, architecture: .arm64, store: fixture.store)
    }
}

@Test func packageQualificationRejectsIncompleteAndWrongArchitectureReceipts() throws {
    let fixture = try PackageQualificationFixture()
    defer { fixture.remove() }
    let incomplete = LinuxNativePackageProductStoreReceipt(
        architecture: .arm64, packageGeneration: "unused",
        references: Array(fixture.receipt.references.dropLast()))
    #expect(throws: (any Error).self) {
        try incomplete.resolve(family: .debian, architecture: .arm64, store: fixture.store)
    }
    #expect(throws: (any Error).self) {
        try fixture.receipt.resolve(family: .debian, architecture: .x86_64, store: fixture.store)
    }
    var duplicate = fixture.receipt.references
    duplicate[0] = duplicate[1]
    #expect(throws: (any Error).self) {
        try LinuxNativePackageProductStoreReceipt(
            architecture: .arm64, packageGeneration: "unused", references: duplicate
        ).resolve(family: .debian, architecture: .arm64, store: fixture.store)
    }
}

@Test func packageQualificationRejectsDifferentStoredProvenance() throws {
    let fixture = try PackageQualificationFixture()
    defer { fixture.remove() }
    let reference = fixture.receipt.references.first { $0.package != nil }!
    let stored = try fixture.store.validatedArtifact(
        reference.artifact, provenance: reference.provenance)
    let alternate = try ProductArtifactEnvelope(
        manifest: stored.envelope.manifest,
        provenance: ProductArtifactProvenance(
            baseCommit: String(repeating: "c", count: 40), branch: "local", dirtyPaths: [],
            sourceAuthority: .localDevelopment))
    _ = try fixture.store.publish(
        alternate, payloadRoot: stored.payloadRoot, archive: stored.archive)
    let references = fixture.receipt.references.map {
        $0 == reference
            ? LinuxNativePackageStoredReference(
                family: $0.family, package: $0.package, artifact: $0.artifact,
                provenance: alternate.provenanceIdentity) : $0
    }
    #expect(throws: (any Error).self) {
        try LinuxNativePackageProductStoreReceipt(
            architecture: .arm64, packageGeneration: "unused", references: references
        ).resolve(family: reference.family, architecture: .arm64, store: fixture.store)
    }
}

private struct PackageQualificationFixture {
    let root: URL
    let producer: URL
    let store: LocalProductArtifactStore
    let receipt: LinuxNativePackageProductStoreReceipt

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "package-qualification-\(UUID())")
        producer = root.appendingPathComponent("producer")
        store = LocalProductArtifactStore(root: FilePath(root.appendingPathComponent("store").path))
        var references: [LinuxNativePackageStoredReference] = []
        let version = "0.0.0-dev.0123456789abcdef"
        let digest = ArtifactDigest.sha256(Array("fixture".utf8))
        for family in LinuxDistributionFamily.allCases {
            var products: [LinuxNativePackageCohortPublication.Product] = []
            var envelopes: [ProductArtifactEnvelope] = []
            let packages = LinuxNativePackageName.allCases.map { name in
                LinuxNativePackageManifest(
                    family: family, name: name,
                    version: LinuxNativePackageCohortContract.packageVersion(
                        canonicalVersion: version, family: family),
                    architecture: "all", summary: name.rawValue, relationships: [], conflicts: [],
                    ownedPaths: [], lifecycle: LinuxNativePackageLifecycle())
            }
            for package in packages {
                let payload = producer.appendingPathComponent(
                    "\(family.rawValue)/\(package.name.rawValue)")
                try write(package, to: payload.appendingPathComponent("package.json"))
                let stored = try publishFixture(
                    payload: payload,
                    arguments: ["family=\(family.rawValue)", "package=\(package.name.rawValue)"],
                    store: store)
                references.append(
                    LinuxNativePackageStoredReference(
                        family: family, package: package.name,
                        artifact: stored.envelope.identity,
                        provenance: stored.envelope.provenanceIdentity))
                products.append(
                    LinuxNativePackageCohortPublication.Product(
                        family: family, package: package.name, archive: package.name.rawValue,
                        archiveDigest: stored.envelope.manifest.archiveDigest,
                        productArtifact: stored.envelope.identity))
                envelopes.append(stored.envelope)
            }
            let payload = producer.appendingPathComponent("\(family.rawValue)/cohort")
            let manifest = LinuxNativePackageCohortManifest(
                family: family, canonicalVersion: version, architecture: .arm64,
                runtimeArtifactDigest: digest, browserPayloadDigest: digest,
                browserBuildManifestDigest: digest, packages: packages)
            try write(manifest, to: payload.appendingPathComponent("cohort.json"))
            try write(products, to: payload.appendingPathComponent("products.json"))
            for (package, envelope) in zip(packages, envelopes) {
                try write(
                    envelope,
                    to: payload.appendingPathComponent(
                        "manifests/\(package.name.rawValue)-\(family.rawValue).product.json"))
            }
            let cohort = try publishFixture(
                payload: payload, arguments: ["family=\(family.rawValue)", "cohort=\(version)"],
                store: store)
            references.append(
                LinuxNativePackageStoredReference(
                    family: family, package: nil, artifact: cohort.envelope.identity,
                    provenance: cohort.envelope.provenanceIdentity))
        }
        receipt = LinuxNativePackageProductStoreReceipt(
            architecture: .arm64, packageGeneration: "producer-generation", references: references)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func publishFixture(
    payload: URL, arguments: [String], store: LocalProductArtifactStore
) throws -> StoredProductArtifact {
    let archive = payload.appendingPathExtension("archive")
    try Data(arguments.joined(separator: "\n").utf8).write(to: archive)
    let envelope = try ProductArtifactBuilder.createEnvelope(
        payloadRoot: FilePath(payload.path), archive: FilePath(archive.path),
        sourceClosure: .sha256(Array("source".utf8)), submoduleClosures: [],
        producingTask: TaskID(rawValue: "fixture.packages"),
        runnerPlatform: RunnerPlatform(operatingSystem: .macOS, architecture: .arm64),
        executionPlatform: .linuxARM64OCI, artifactTarget: .linuxARM64,
        toolchainIdentity: .sha256(Array("toolchain".utf8)), buildConfiguration: .release,
        semanticBuildArguments: arguments, executables: [], producerTrustDomain: .nucleusBuilder,
        requiredQualificationRoles: [.bundleIntegrity],
        provenance: ProductArtifactProvenance(
            baseCommit: String(repeating: "b", count: 40), branch: "local", dirtyPaths: [],
            sourceAuthority: .localDevelopment))
    return try store.publish(
        envelope, payloadRoot: FilePath(payload.path), archive: FilePath(archive.path))
}

private func write<T: Encodable>(_ value: T, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(value).write(to: url)
}

@Test(
    arguments: [LinuxDistributionFamily.rpm, .arch],
    ["/tmp/qualification", "/declared-output/inspection"])
func packageQualificationArchiveInspectionKeepsStoreReadOnly(
    family: LinuxDistributionFamily, scratchRoot: String
)
    async throws
{
    let archive = FilePath("/read-only-store/product.archive")
    let files = ActionFileSystem(
        metadata: { _ in nil }, contentsEqual: { _, _ in false },
        createDirectory: { path in #expect(path.string.hasPrefix(scratchRoot + "/")) },
        copy: { _, destination in #expect(destination.string.hasPrefix(scratchRoot + "/")) },
        remove: { path in #expect(path.string.hasPrefix(scratchRoot + "/")) },
        setPermissions: { path, _ in #expect(path.string.hasPrefix(scratchRoot + "/")) },
        write: { _, path in #expect(path.string.hasPrefix(scratchRoot + "/")) })
    let context = ActionContext(
        files: files, cancellation: ActionCancellation {}, logger: ActionLogger { _ in },
        commands: ActionCommandExecutor { command in
            let args = command.arguments
            if command.executable == .named("rpm") {
                #expect(args.contains(archive.string))
                #expect(args[0] == "--dbpath" && args[1].hasPrefix(scratchRoot + "/"))
                return CommandResult(
                    status: 0, standardOutput: args.contains("--qf") ? "nucleus 1-1 all" : "")
            }
            if command.executable == .named("pacman") {
                #expect(args.contains(archive.string))
                #expect(args[0] == "--dbpath" && args[1].hasPrefix(scratchRoot + "/"))
                return CommandResult(status: 0)
            }
            if command.executable == .named("tar") {
                #expect(args.contains(archive.string))
                if args.contains(".PKGINFO") {
                    return CommandResult(
                        status: 0,
                        standardOutput:
                            "pkgname = nucleus\npkgver = 1-1\narch = all\nsize = 1\nxdata = pkgtype=pkg\n"
                    )
                }
                if args.contains(".BUILDINFO") {
                    return CommandResult(
                        status: 0, standardOutput: "format = 2\nbuildtool = collider\n")
                }
                if let index = args.firstIndex(of: "-C") {
                    #expect(args[index + 1].hasPrefix(scratchRoot + "/"))
                    #expect(args.last == ".MTREE")
                } else {
                    #expect(args.contains("-tvf"))
                }
                return CommandResult(status: 0)
            }
            #expect(command.executable == .named("gzip"))
            #expect(args == ["-dc", args.last!])
            #expect(args.last!.hasPrefix(scratchRoot + "/"))
            return CommandResult(status: 0, standardOutput: "#mtree\n")
        },
        downloads: ActionDownloader { _, _ in },
        containers: ActionContainerExecutor(
            prepareImage: { _ in },
            run: { _ in
                Issue.record("archive inspection must not start another container")
                return CommandResult(status: 1)
            }))
    try await AssembleLinuxNativePackagesAction.validate(
        package: LinuxNativePackageManifest(
            family: family, name: .complete, version: "1-1", architecture: "all",
            summary: "fixture", relationships: [], conflicts: [], ownedPaths: [],
            lifecycle: LinuxNativePackageLifecycle()),
        archive: archive, scratchRoot: FilePath(scratchRoot), context: context)
}
