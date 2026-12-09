import ColliderCore
import ColliderPlatformC
import Crypto
import Foundation
import SystemPackage

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Task products in an OCI registry, trusted only when protected main built
/// them.
///
/// A product is one OCI manifest tagged with its task identity: the config
/// blob is the `TaskProductManifest`, and each declared output is one layer, a
/// tar of that output alone. Protected-main CI publishes the products it
/// builds and attests each manifest with `actions/attest`; every other
/// machine, CI or developer, fetches. A product is imported only when GitHub's
/// attestation for its manifest digest names this repository, the CI workflow,
/// and `refs/heads/main`, and every blob matches its digest. Anything else is
/// built locally, so a missing, tampered, or foreign product costs time and
/// never correctness.
public struct RegistryTaskProductStore: TaskProductStore {
    public struct Configuration: Sendable {
        public var registry: String
        public var repository: String
        /// The repository whose protected-main workflow signs products.
        public var sourceRepository: String
        public var signerWorkflow: String
        public var sourceRef: String
        public var token: String?
        /// Set only in protected-main CI.
        public var publishes: Bool
        /// Where a publishing run lists the manifest digests it pushed, for the
        /// workflow's attestation step.
        public var attestationSubjects: FilePath?
        public var scratch: FilePath

        public init(
            registry: String = "ghcr.io",
            repository: String = "nucleus-os/products",
            sourceRepository: String = "nucleus-os/nucleus",
            signerWorkflow: String = "nucleus-os/nucleus/.github/workflows/ci.yml",
            sourceRef: String = "refs/heads/main",
            token: String?,
            publishes: Bool,
            attestationSubjects: FilePath?,
            scratch: FilePath
        ) {
            self.registry = registry
            self.repository = repository
            self.sourceRepository = sourceRepository
            self.signerWorkflow = signerWorkflow
            self.sourceRef = sourceRef
            self.token = token
            self.publishes = publishes
            self.attestationSubjects = attestationSubjects
            self.scratch = scratch
        }

        /// The store an invocation's environment configures:
        /// `NUCLEUS_PRODUCT_STORE_TOKEN` or `GITHUB_TOKEN` authenticates,
        /// `NUCLEUS_PRODUCT_PUBLISH=1` publishes, and
        /// `NUCLEUS_PRODUCT_ATTESTATION_SUBJECTS` names the subjects file.
        /// `NUCLEUS_PRODUCT_STORE=off` disables the store.
        public static func fromEnvironment(
            _ environment: [String: String],
            scratch: FilePath
        ) -> Configuration? {
            guard environment["NUCLEUS_PRODUCT_STORE"] != "off" else { return nil }
            let token =
                environment["NUCLEUS_PRODUCT_STORE_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
                ?? environment["GITHUB_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
            return Configuration(
                token: token,
                publishes: environment["NUCLEUS_PRODUCT_PUBLISH"] == "1",
                attestationSubjects: environment["NUCLEUS_PRODUCT_ATTESTATION_SUBJECTS"]
                    .flatMap { $0.isEmpty ? nil : FilePath($0) },
                scratch: scratch)
        }
    }

    private let configuration: Configuration
    private let client: RegistryClient
    private static let verification = NSLock()

    public init(configuration: Configuration) {
        self.configuration = configuration
        self.client = RegistryClient(
            registry: configuration.registry,
            repository: configuration.repository,
            token: configuration.token)
    }

    /// A store that cannot be reached, a registry that refuses this machine,
    /// or a product that fails verification all mean the same thing to the
    /// run: the task builds here.
    public func fetch(
        _ task: TaskDeclaration,
        identity: ArtifactDigest,
        placement: IdentityPathMap
    ) async throws -> Bool {
        guard task.isProductEligible(placement: placement) else { return false }
        do {
            try await importProduct(task, identity: identity, placement: placement)
            return true
        } catch let miss as ProductMiss {
            if case .rejected(let reason) = miss {
                Self.report("\(task.id.rawValue): product rejected, building here: \(reason)")
            }
            return false
        } catch {
            Self.report("\(task.id.rawValue): product fetch failed, building here: \(error)")
            return false
        }
    }

    /// Why a fetch fell back to building. An absent product is the ordinary
    /// case and stays quiet; a product that exists but is refused names its
    /// reason on standard error, so a store that never serves is visible.
    private enum ProductMiss: Error {
        case absent
        case rejected(String)
    }

    private static func report(_ message: String) {
        FileHandle.standardError.write(Data(("collider: " + message + "\n").utf8))
    }

    private func importProduct(
        _ task: TaskDeclaration,
        identity: ArtifactDigest,
        placement: IdentityPathMap
    ) async throws {
        guard
            let (manifestBytes, manifestDigest) = try await client.manifest(
                tag: Self.tag(identity))
        else { throw ProductMiss.absent }
        let staging = configuration.scratch.appending(
            "fetch-\(identity.hexadecimal)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            atPath: staging.string, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: staging.string) }
        if let failure = try verifyAttestation(
            manifest: manifestBytes, digest: manifestDigest, staging: staging)
        {
            throw ProductMiss.rejected("attestation of \(manifestDigest): \(failure)")
        }
        let manifest = try JSONDecoder().decode(OCIManifest.self, from: manifestBytes)
        let configBytes = try await client.blob(manifest.config.digest)
        guard Self.digest(configBytes) == manifest.config.digest else {
            throw ProductMiss.rejected("config blob does not match its digest")
        }
        let product = try JSONDecoder().decode(TaskProductManifest.self, from: configBytes)
        guard product.task == task.id, product.identity == identity,
            product.entries.count == manifest.layers.count
        else { throw ProductMiss.rejected("manifest names another task or identity") }

        var placed: [(entry: TaskProductManifest.Entry, staged: FilePath)] = []
        for (index, (entry, layer)) in zip(product.entries, manifest.layers).enumerated() {
            guard
                let destination = placement.resolve(
                    root: entry.root, relativePath: entry.relativePath),
                task.productPaths.contains(where: { $0.path == destination })
            else {
                throw ProductMiss.rejected(
                    "entry \(entry.relativePath) is not a declared product path")
            }
            let archive = staging.appending("layer-\(index).tar")
            try await client.download(layer.digest, to: archive)
            guard try Self.digest(file: archive) == layer.digest else {
                throw ProductMiss.rejected("layer \(layer.digest) does not match its digest")
            }
            let extracted = staging.appending("layer-\(index)")
            try FileManager.default.createDirectory(
                atPath: extracted.string, withIntermediateDirectories: true)
            _ = try runTool("tar", ["-xf", archive.string, "-C", extracted.string])
            placed.append((entry, extracted.appending(entry.archivePath)))
            _ = destination
        }
        try Self.place(placed, placement: placement)
    }

    /// Moves a fetched product's extracted entries to their declared paths,
    /// each entry before any entry beneath it.
    ///
    /// An entry that is a symbolic link stands for a directory its producer
    /// keeps elsewhere in the same scratch -- a Swift build's products link
    /// into SwiftPM's bin directory -- and the product's other entries may lie
    /// beneath it. The link is placed through an atomic rename, because tasks
    /// that share a build context import the same link concurrently. When
    /// entries lie beneath it, the directory it names is created, so they land
    /// where a local build of that context puts its products; a link that
    /// names a path outside its own placement root names the producer's host,
    /// and such a product has nowhere to put those entries here.
    package static func place(
        _ entries: [(entry: TaskProductManifest.Entry, staged: FilePath)],
        placement: IdentityPathMap
    ) throws {
        let manager = FileManager.default
        func isSymbolicLink(_ path: FilePath) -> Bool {
            (try? manager.destinationOfSymbolicLink(atPath: path.string)) != nil
        }
        let ordered = try entries.enumerated().map { index, item in
            guard
                let destination = placement.resolve(
                    root: item.entry.root, relativePath: item.entry.relativePath),
                let root = placement.resolve(root: item.entry.root, relativePath: "")
            else {
                throw ProductMiss.rejected(
                    "entry \(item.entry.relativePath) has no placement on this machine")
            }
            return (index: index, staged: item.staged, destination: destination, root: root)
        }
        .sorted {
            ($0.destination.components.count, $0.index)
                < ($1.destination.components.count, $1.index)
        }
        for item in ordered {
            if let target = try? manager.destinationOfSymbolicLink(atPath: item.staged.string) {
                let holdsEntries = ordered.contains {
                    $0.destination != item.destination
                        && $0.destination.isContained(in: item.destination)
                }
                if holdsEntries {
                    let named =
                        FilePath(target).isAbsolute
                        ? FilePath(target)
                        : item.destination.removingLastComponent().appending(target)
                    guard named.isContained(in: item.root) else {
                        throw ProductMiss.rejected(
                            "\(item.destination) links to \(target), outside \(item.root)")
                    }
                    try manager.createDirectory(
                        atPath: named.lexicallyNormalized().string,
                        withIntermediateDirectories: true)
                }
                try manager.createDirectory(
                    atPath: item.destination.removingLastComponent().string,
                    withIntermediateDirectories: true)
                if !isSymbolicLink(item.destination),
                    manager.fileExists(atPath: item.destination.string)
                {
                    try manager.removeItem(atPath: item.destination.string)
                }
                let candidate = item.destination.removingLastComponent().appending(
                    ".\(item.destination.lastComponent?.string ?? "link").\(UUID().uuidString)")
                try manager.createSymbolicLink(
                    atPath: candidate.string, withDestinationPath: target)
                guard unsafe collider_replace(candidate.string, item.destination.string) == 0
                else {
                    let failure = Errno(rawValue: errno)
                    try? manager.removeItem(atPath: candidate.string)
                    throw failure
                }
                continue
            }
            try manager.createDirectory(
                atPath: item.destination.removingLastComponent().string,
                withIntermediateDirectories: true)
            if manager.fileExists(atPath: item.destination.string)
                || isSymbolicLink(item.destination)
            {
                try manager.removeItem(atPath: item.destination.string)
            }
            try manager.moveItem(atPath: item.staged.string, toPath: item.destination.string)
        }
    }

    public func publish(
        _ task: TaskDeclaration,
        identity: ArtifactDigest,
        placement: IdentityPathMap
    ) async throws {
        guard configuration.publishes, task.isProductEligible(placement: placement) else {
            return
        }
        let staging = configuration.scratch.appending(
            "publish-\(identity.hexadecimal)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            atPath: staging.string, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: staging.string) }

        var entries: [TaskProductManifest.Entry] = []
        var layers: [OCIDescriptor] = []
        for (index, output) in task.productPaths.enumerated() {
            let (root, relative) = placement.placement(of: output.path)!
            let name = output.path.lastComponent?.string ?? "output"
            let archive = staging.appending("layer-\(index).tar")
            _ = try runTool(
                "tar",
                [
                    "-cf", archive.string,
                    "-C", output.path.removingLastComponent().string, name,
                ])
            let digest = try Self.digest(file: archive)
            try await client.upload(file: archive, digest: digest)
            layers.append(
                OCIDescriptor(
                    mediaType: "application/vnd.oci.image.layer.v1.tar",
                    digest: digest,
                    size: try Self.size(of: archive)))
            entries.append(
                TaskProductManifest.Entry(
                    root: root,
                    relativePath: relative,
                    validation: output.validation,
                    archivePath: name))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let config = try encoder.encode(
            TaskProductManifest(task: task.id, identity: identity, entries: entries))
        let configDigest = Self.digest(config)
        try await client.upload(data: config, digest: configDigest)
        let manifest = OCIManifest(
            schemaVersion: 2,
            mediaType: OCIManifest.mediaType,
            artifactType: "application/vnd.nucleus.task-product.v1",
            config: OCIDescriptor(
                mediaType: "application/vnd.nucleus.task-product.config.v1+json",
                digest: configDigest,
                size: Int64(config.count)),
            layers: layers)
        let manifestBytes = try encoder.encode(manifest)
        let manifestDigest = try await client.putManifest(
            manifestBytes, tag: Self.tag(identity))
        if let subjects = configuration.attestationSubjects {
            try appendLine(
                "\(manifestDigest.dropFirst("sha256:".count))  "
                    + "\(configuration.registry)/\(configuration.repository)",
                to: subjects)
        }
    }

    // MARK: - Verification

    /// Verifies the manifest's provenance and returns why it failed, or nil.
    /// The manifest bytes go to `gh` as a file, whose sha256 is the manifest
    /// digest the attestation names: an `oci://` subject would make `gh`
    /// resolve the image through Docker's registry credentials, which no CI
    /// job or developer machine is asked to configure.
    private func verifyAttestation(
        manifest: Data, digest: String, staging: FilePath
    ) throws -> String? {
        guard Self.digest(manifest) == digest else {
            return "manifest bytes do not match \(digest)"
        }
        let subject = staging.appending("manifest.json")
        try manifest.write(to: URL(fileURLWithPath: subject.string))
        // One verification at a time: concurrent first runs of `gh` race to
        // initialize its shared Sigstore trust root, and the losers fail with
        // "public good verifier is not available".
        let (status, errors) = try Self.verification.withLock {
            try runTool(
                "gh",
                [
                    "attestation", "verify", subject.string,
                    "--repo", configuration.sourceRepository,
                    "--signer-workflow", configuration.signerWorkflow,
                    "--source-ref", configuration.sourceRef,
                ],
                environment: configuration.token.map { ["GH_TOKEN": $0] } ?? [:],
                allowFailure: true)
        }
        return status == 0 ? nil : errors.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Helpers

    static func tag(_ identity: ArtifactDigest) -> String {
        "sha256-\(identity.hexadecimal)"
    }

    static func digest(_ data: Data) -> String {
        "sha256:" + hexadecimal(SHA256.hash(data: data))
    }

    static func digest(file: FilePath) throws -> String {
        guard let handle = FileHandle(forReadingAtPath: file.string) else {
            throw RegistryFailure("cannot read \(file)")
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return "sha256:" + hexadecimal(hasher.finalize())
    }

    private static func hexadecimal(_ digest: SHA256.Digest) -> String {
        let symbols = Array("0123456789abcdef")
        var result = ""
        for byte in digest {
            result.append(symbols[Int(byte >> 4)])
            result.append(symbols[Int(byte & 0x0f)])
        }
        return result
    }

    static func size(of file: FilePath) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.string)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func appendLine(_ line: String, to file: FilePath) throws {
        let data = Data((line + "\n").utf8)
        if !FileManager.default.fileExists(atPath: file.string) {
            guard FileManager.default.createFile(atPath: file.string, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.string])
            }
        }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: file.string))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    @discardableResult
    private func runTool(
        _ name: String,
        _ arguments: [String],
        environment: [String: String] = [:],
        allowFailure: Bool = false
    ) throws -> (status: Int32, errors: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [name] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging(
            environment, uniquingKeysWith: { $1 })
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0, !allowFailure {
            throw RegistryFailure(
                "\(name) \(arguments.first ?? "") failed: "
                    + String(decoding: message, as: UTF8.self))
        }
        return (process.terminationStatus, String(decoding: message, as: UTF8.self))
    }
}

struct RegistryFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct OCIDescriptor: Codable, Hashable {
    let mediaType: String
    let digest: String
    let size: Int64
}

struct OCIManifest: Codable, Hashable {
    static let mediaType = "application/vnd.oci.image.manifest.v1+json"
    let schemaVersion: Int
    let mediaType: String
    let artifactType: String?
    let config: OCIDescriptor
    let layers: [OCIDescriptor]
}

/// The OCI distribution API calls a task product store makes.
final class RegistryClient: Sendable {
    private let registry: String
    private let repository: String
    private let credential: String?
    private let session: URLSession
    private let bearer = BearerCache()

    init(registry: String, repository: String, token: String?) {
        self.registry = registry
        self.repository = repository
        self.credential = token
        self.session = Self.sharedSession
    }

    /// One session for the process, never released. On Linux, Foundation
    /// aborts when a released session's curl multi handle outlives it, and a
    /// process plans and executes more than once.
    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        return URLSession(configuration: configuration)
    }()

    private var base: String { "https://\(registry)/v2/\(repository)" }

    func manifest(tag: String) async throws -> (Data, String)? {
        var request = URLRequest(url: URL(string: "\(base)/manifests/\(tag)")!)
        request.setValue(OCIManifest.mediaType, forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request, scope: "pull")
        switch response.statusCode {
        case 200:
            let digest =
                response.value(forHTTPHeaderField: "Docker-Content-Digest")
                ?? RegistryTaskProductStore.digest(data)
            guard digest == RegistryTaskProductStore.digest(data) else {
                throw RegistryFailure("manifest \(tag) does not match its digest")
            }
            return (data, digest)
        case 404: return nil
        default:
            throw RegistryFailure("manifest \(tag): HTTP \(response.statusCode)")
        }
    }

    func blob(_ digest: String) async throws -> Data {
        let request = URLRequest(url: URL(string: "\(base)/blobs/\(digest)")!)
        let (data, response) = try await send(request, scope: "pull")
        guard response.statusCode == 200 else {
            throw RegistryFailure("blob \(digest): HTTP \(response.statusCode)")
        }
        return data
    }

    func download(_ digest: String, to file: FilePath) async throws {
        let data = try await blob(digest)
        guard FileManager.default.createFile(atPath: file.string, contents: data) else {
            throw RegistryFailure("cannot write \(file)")
        }
    }

    func upload(file: FilePath, digest: String) async throws {
        guard let data = FileManager.default.contents(atPath: file.string) else {
            throw RegistryFailure("cannot read \(file)")
        }
        try await upload(data: data, digest: digest)
    }

    func upload(data: Data, digest: String) async throws {
        var head = URLRequest(url: URL(string: "\(base)/blobs/\(digest)")!)
        head.httpMethod = "HEAD"
        if try await send(head, scope: "pull,push").1.statusCode == 200 { return }
        var start = URLRequest(url: URL(string: "\(base)/blobs/uploads/")!)
        start.httpMethod = "POST"
        let (_, started) = try await send(start, scope: "pull,push")
        guard started.statusCode == 202,
            let location = started.value(forHTTPHeaderField: "Location")
        else {
            throw RegistryFailure("upload of \(digest): HTTP \(started.statusCode)")
        }
        let absolute =
            location.hasPrefix("http") ? location : "https://\(registry)\(location)"
        let separator = absolute.contains("?") ? "&" : "?"
        var put = URLRequest(url: URL(string: "\(absolute)\(separator)digest=\(digest)")!)
        put.httpMethod = "PUT"
        put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        put.httpBody = data
        let (_, finished) = try await send(put, scope: "pull,push")
        guard finished.statusCode == 201 else {
            throw RegistryFailure("upload of \(digest): HTTP \(finished.statusCode)")
        }
    }

    func putManifest(_ manifest: Data, tag: String) async throws -> String {
        var request = URLRequest(url: URL(string: "\(base)/manifests/\(tag)")!)
        request.httpMethod = "PUT"
        request.setValue(OCIManifest.mediaType, forHTTPHeaderField: "Content-Type")
        request.httpBody = manifest
        let (_, response) = try await send(request, scope: "pull,push")
        guard response.statusCode == 201 else {
            throw RegistryFailure("manifest \(tag): HTTP \(response.statusCode)")
        }
        return RegistryTaskProductStore.digest(manifest)
    }

    private func send(
        _ original: URLRequest,
        scope: String
    ) async throws -> (Data, HTTPURLResponse) {
        var request = original
        if let token = try await bearerToken(scope: scope) {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RegistryFailure("\(registry) returned no HTTP response")
        }
        return (data, http)
    }

    /// A registry bearer token for the repository, exchanged from the
    /// configured GitHub token, or an anonymous one for a public repository.
    private func bearerToken(scope: String) async throws -> String? {
        if let cached = bearer.token(for: scope) { return cached }
        let url = URL(
            string:
                "https://\(registry)/token?service=\(registry)"
                + "&scope=repository:\(repository):\(scope)")!
        var request = URLRequest(url: url)
        if let credential {
            let basic = Data("nucleus:\(credential)".utf8).base64EncodedString()
            request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        struct Token: Decodable { let token: String }
        let token = try JSONDecoder().decode(Token.self, from: data).token
        bearer.store(token, for: scope)
        return token
    }
}

private final class BearerCache: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    func token(for scope: String) -> String? {
        lock.withLock { tokens[scope] }
    }

    func store(_ token: String, for scope: String) {
        lock.withLock { tokens[scope] = token }
    }
}
