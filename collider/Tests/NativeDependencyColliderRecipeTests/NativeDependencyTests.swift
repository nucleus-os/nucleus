import ColliderCore
import ColliderRuntime
import Foundation
import NativeDependencyColliderRecipe
import SystemPackage
import Testing

/// A repository whose index pins `third-party/lib` as a gitlink with no
/// checkout behind it, as a CI clone without submodules has.
private struct Repository {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "collider-native-deps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("patches"), withIntermediateDirectories: true)
        try git("init", "--quiet")
        try pin("1111111111111111111111111111111111111111")
        try write("lock v1", to: "bun.lock")
        try write("patch a", to: "patches/a.patch")
    }

    var path: FilePath { FilePath(root.path) }

    func pin(_ commit: String) throws {
        try git("update-index", "--add", "--cacheinfo", "160000,\(commit),third-party/lib")
    }

    func write(_ contents: String, to relative: String) throws {
        try Data(contents.utf8).write(to: root.appendingPathComponent(relative))
    }

    func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", root.path] + arguments
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func dependency(
    revision: Int = 1,
    arguments: String = "is_official_build=true"
) -> NativeDependency {
    NativeDependency(
        name: "lib", platform: "linux-x86_64", revision: revision,
        inputs: [
            .gitlink("third-party/lib"), .file("bun.lock"), .directory("patches"),
            .value(name: "arguments", value: arguments),
        ])
}

@Test func fingerprintsFollowDeclaredInputsAlone() throws {
    let repository = try Repository()
    defer { repository.remove() }
    let base = try dependency().fingerprint(repositoryRoot: repository.path)
    #expect(try dependency().fingerprint(repositoryRoot: repository.path) == base)

    #expect(try dependency(revision: 2).fingerprint(repositoryRoot: repository.path) != base)
    #expect(
        try dependency(arguments: "is_official_build=false")
            .fingerprint(repositoryRoot: repository.path) != base)

    try repository.write("patch b", to: "patches/b.patch")
    let patched = try dependency().fingerprint(repositoryRoot: repository.path)
    #expect(patched != base)

    try repository.write("lock v2", to: "bun.lock")
    let locked = try dependency().fingerprint(repositoryRoot: repository.path)
    #expect(locked != patched)

    try repository.pin("2222222222222222222222222222222222222222")
    #expect(try dependency().fingerprint(repositoryRoot: repository.path) != locked)
}

@Test func aPathThatIsNotAGitlinkIsAnError() throws {
    let repository = try Repository()
    defer { repository.remove() }
    let missing = NativeDependency(
        name: "lib", platform: "linux-x86_64", revision: 1,
        inputs: [.gitlink("third-party/absent")])
    #expect(throws: NativeDependencyFailure.self) {
        try missing.fingerprint(repositoryRoot: repository.path)
    }
}

private func context(_ files: ActionFileSystem) -> ActionContext {
    ActionContext(
        files: files,
        cancellation: ActionCancellation {},
        logger: ActionLogger { _ in },
        commands: ActionCommandExecutor { _ in CommandResult(status: 1) },
        downloads: ActionDownloader { _, _ in })
}

@Test func packagingKeepsLibrariesAndOnlyHeadersAndInstallingCopiesTheBuild() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-native-package-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = FilePath(directory.path)
    let manager = FileManager.default
    for path in ["out", "source/include/core", "source/src/gpu"] {
        try manager.createDirectory(
            atPath: root.appending(path).string, withIntermediateDirectories: true)
    }
    for path in [
        "out/libskia.a", "source/include/core/SkCanvas.h", "source/src/gpu/Table.def",
        "source/src/gpu/Device.cpp", "source/BUILD.gn",
    ] {
        try Data(path.utf8).write(to: URL(fileURLWithPath: root.appending(path).string))
    }
    let layout = NativeDependencyLayout(cacheRoot: root.appending("cache"))
    let skia = NativeDependency(name: "skia", platform: "macos-arm64", revision: 1, inputs: [])
    let fingerprint = ArtifactDigest.sha256(Array("fingerprint".utf8))
    let build = layout.build(skia, fingerprint: fingerprint)
    let files = ColliderRuntime().actionFileSystem()

    let package = PackageNativeDependencyAction(
        entries: [
            .init(source: root.appending("out"), destination: "lib", selection: .all),
            .init(
                source: root.appending("source"), destination: "include/skia",
                selection: .headers),
        ],
        destination: build)
    try await package.execute(in: context(files))
    for kept in [
        "lib/libskia.a", "include/skia/include/core/SkCanvas.h",
        "include/skia/src/gpu/Table.def",
    ] {
        #expect(manager.fileExists(atPath: build.appending(kept).string))
    }
    for dropped in ["include/skia/src/gpu/Device.cpp", "include/skia/BUILD.gn"] {
        #expect(!manager.fileExists(atPath: build.appending(dropped).string))
    }

    let (task, tree) = try NativeDependencyTasks.consumer(
        skia, fingerprint: fingerprint, layout: layout)
    #expect(task.id.rawValue == "native-deps.skia.macos-arm64")
    let install = try #require(task.action)
    try await install.execute(in: context(files))
    #expect(manager.fileExists(atPath: tree.path.appending("lib/libskia.a").string))

    // A fingerprint nothing built fails with the command that builds it.
    let other = ArtifactDigest.sha256(Array("other".utf8))
    let (missing, _) = try NativeDependencyTasks.consumer(
        skia, fingerprint: other, layout: layout)
    await #expect(throws: NativeDependencyFailure.self) {
        try await #require(missing.action).execute(in: context(files))
    }
}
