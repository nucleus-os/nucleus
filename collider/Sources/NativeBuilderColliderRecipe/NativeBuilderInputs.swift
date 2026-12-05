import ColliderCore
import Foundation
import SystemPackage

struct NativeBuilderInputManifest: Decodable, Hashable, Sendable {
    struct Archive: Decodable, Hashable, Sendable {
        let name: String
        let url: String
        let sha256: String
    }

    struct APTRepository: Decodable, Hashable, Sendable {
        let suite: String
        let inReleaseSHA256: String
    }

    let ubuntuSnapshot: String
    let archives: [Archive]
    let aptRepositories: [APTRepository]

    /// Where the image unpacks the Android NDK.
    ///
    /// Derived from the archive this manifest already names rather than
    /// written down a second time. The release is spelled into the path -- the
    /// zip expands to a directory named for it -- so a bump that changed the
    /// archive and left a literal behind pointed a build at a directory the
    /// image no longer contains. Deriving it means the manifest is the only
    /// place the release appears outside the Containerfile that consumes this
    /// same name.
    var androidNDKRoot: String {
        get throws {
            guard
                let archive = archives.first(where: {
                    $0.name.hasPrefix("android-ndk-") && $0.name.hasSuffix("-linux.zip")
                })
            else { throw NativeBuilderInputFailure.invalidManifest }
            return "/opt/\(archive.name.dropLast("-linux.zip".count))"
        }
    }

    static func load(from path: FilePath) throws -> Self {
        let data = try Data(contentsOf: URL(filePath: path.string))
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        guard !manifest.ubuntuSnapshot.isEmpty,
            !manifest.archives.isEmpty,
            !manifest.aptRepositories.isEmpty,
            Set(manifest.archives.map(\.name)).count == manifest.archives.count,
            Set(manifest.aptRepositories.map(\.suite)).count
                == manifest.aptRepositories.count,
            manifest.aptRepositories.allSatisfy({
                !$0.suite.isEmpty && ArtifactDigest(sha256Hex: $0.inReleaseSHA256) != nil
            })
        else {
            throw NativeBuilderInputFailure.invalidManifest
        }
        return manifest
    }
}

struct SwiftPMOverlayInputManifest: Decodable, Hashable, Sendable {
    let swiftPackageManagerRevision: String
    let swiftBuildRevision: String
    let sourceDateEpoch: UInt64

    static func load(from path: FilePath) throws -> Self {
        let data = try Data(contentsOf: URL(filePath: path.string))
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        guard isGitRevision(manifest.swiftPackageManagerRevision),
            isGitRevision(manifest.swiftBuildRevision),
            manifest.sourceDateEpoch > 0
        else {
            throw NativeBuilderInputFailure.invalidManifest
        }
        return manifest
    }

    private static func isGitRevision(_ value: String) -> Bool {
        value.count == 40 && value.allSatisfy(\.isHexDigit)
    }
}

struct NativeBuilderDownload: Hashable, Sendable {
    enum Placement: Hashable, Sendable {
        case archive(String)
        case aptRelease(snapshot: String, suite: String)
        case aptIndex(String)
        case aptPackage(role: String, digest: String)
    }

    let identity: DownloadActionIdentity
    let placement: Placement
}

extension NativeBuilderInputManifest {
    func downloads(root: FilePath) throws -> [NativeBuilderDownload] {
        try archives.map { archive in
            NativeBuilderDownload(
                identity: DownloadActionIdentity(
                    specification: try nativeBuilderDownloadSpec(
                        url: archive.url,
                        digest: try nativeBuilderSHA256(archive.sha256)),
                    destination: root.appending(archive.name)),
                placement: .archive(archive.name))
        }
            + aptRepositories.map { repository in
                NativeBuilderDownload(
                    identity: DownloadActionIdentity(
                        specification: try nativeBuilderDownloadSpec(
                            url: "https://snapshot.ubuntu.com/ubuntu/"
                                + "\(ubuntuSnapshot)/dists/\(repository.suite)/InRelease",
                            digest: try nativeBuilderSHA256(repository.inReleaseSHA256)),
                        destination: root.appending(
                            "releases/\(repository.suite).InRelease")),
                    placement: .aptRelease(
                        snapshot: ubuntuSnapshot,
                        suite: repository.suite))
            }
    }
}

func nativeBuilderAPTIndexDownloads(
    releases: [NativeBuilderDownload],
    root: FilePath,
    files: ActionFileSystem
) throws -> [NativeBuilderDownload] {
    try releases.flatMap { download -> [NativeBuilderDownload] in
        guard case .aptRelease(let snapshot, let suite) = download.placement else {
            return []
        }
        let contents = String(
            decoding: try files.read(download.identity.destination),
            as: UTF8.self)
        let records = try ubuntuSnapshotIndexRecords(contents)
        return try ["main", "universe"].flatMap { component in
            try ["arm64", "amd64"].map { architecture in
                let relativePath =
                    "\(component)/binary-\(architecture)/Packages.gz"
                guard let record = records[relativePath] else {
                    throw NativeBuilderInputFailure.invalidPackageIndex
                }
                let name = "\(suite)_\(component)_\(architecture).Packages.gz"
                return NativeBuilderDownload(
                    identity: DownloadActionIdentity(
                        specification: try nativeBuilderDownloadSpec(
                            url: "https://snapshot.ubuntu.com/ubuntu/\(snapshot)/dists/"
                                + "\(suite)/\(relativePath)",
                            digest: record.digest,
                            maximumResponseSize: record.size),
                        destination: root.appending("indexes/\(name)")),
                    placement: .aptIndex(name))
            }
        }
    }
}

/// The `SHA512` file list of a signed `InRelease`.
///
/// Ubuntu 26.10 stopped publishing the `MD5Sum`, `SHA1`, and `SHA256` lists,
/// so SHA-512 is the only digest that ties an index to the signed release.
private func ubuntuSnapshotIndexRecords(
    _ inRelease: String
) throws -> [String: (digest: ArtifactDigest, size: Int64)] {
    guard let section = inRelease.range(of: "\nSHA512:\n") else {
        throw NativeBuilderInputFailure.invalidPackageIndex
    }
    var records: [String: (digest: ArtifactDigest, size: Int64)] = [:]
    for line in inRelease[section.upperBound...].split(separator: "\n") {
        guard line.first == " " else { break }
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count == 3,
            let size = Int64(fields[1]),
            size >= 0,
            let digest = ArtifactDigest(sha512Hex: String(fields[0]))
        else {
            throw NativeBuilderInputFailure.invalidPackageIndex
        }
        records[String(fields[2])] = (digest, size)
    }
    guard !records.isEmpty else {
        throw NativeBuilderInputFailure.invalidPackageIndex
    }
    return records
}

func nativeBuilderPackageDownloads(
    manifest: String,
    root: FilePath
) throws -> [NativeBuilderDownload] {
    try manifest.split(whereSeparator: \.isNewline).map { line in
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count == 4,
            fields[0] == "install" || fields[0] == "extract",
            let size = Int64(fields[2]),
            size > 0
        else {
            throw NativeBuilderInputFailure.invalidPackageClosure
        }
        let role = String(fields[0])
        guard let digest = ArtifactDigest(sha512Hex: String(fields[3])) else {
            throw NativeBuilderInputFailure.invalidPackageClosure
        }
        return NativeBuilderDownload(
            identity: DownloadActionIdentity(
                specification: try nativeBuilderDownloadSpec(
                    url: String(fields[1]),
                    digest: digest,
                    maximumResponseSize: size),
                destination: root.appending("packages/\(digest.hexadecimal).deb")),
            placement: .aptPackage(role: role, digest: digest.hexadecimal))
    }
}

private func nativeBuilderSHA256(_ hexadecimal: String) throws -> ArtifactDigest {
    guard let digest = ArtifactDigest(sha256Hex: hexadecimal) else {
        throw NativeBuilderInputFailure.invalidManifest
    }
    return digest
}

private func nativeBuilderDownloadSpec(
    url urlString: String,
    digest: ArtifactDigest,
    maximumResponseSize: Int64 = .max
) throws -> DownloadSpec {
    guard let url = URL(string: urlString) else {
        throw NativeBuilderInputFailure.invalidManifest
    }
    return try DownloadSpec(
        url: url,
        permittedRedirectOrigins: [
            "https://codeload.github.com",
            "https://dl.google.com",
            "https://download.swift.org",
            "https://github.com",
            "https://nodejs.org",
            "https://release-assets.githubusercontent.com",
            "https://snapshot.ubuntu.com",
        ],
        expectedDigest: digest,
        maximumResponseSize: maximumResponseSize,
        acceptedMediaTypes: [
            "application/gzip",
            "application/octet-stream",
            "application/vnd.debian.binary-package",
            "application/x-debian-package",
            "application/x-gzip",
            "text/plain",
            "application/x-xz",
            "application/x-zip-compressed",
            "application/zip",
        ],
        requestTimeoutSeconds: 600,
        inactivityTimeoutSeconds: 60,
        maximumRetries: 2,
        resumption: .validatorRequired)
}

enum NativeBuilderInputFailure: Error {
    case invalidManifest
    case invalidPackageIndex
    case invalidPackageClosure
}
