import ColliderCore
import ColliderRuntime
import Foundation
import ReactNativeColliderRecipe
import Synchronization
import SystemPackage
import Testing

/// The workspace bun installs in persists between runs. A member or patch the
/// checkout no longer has is gone from it when bun next runs: bun resolves
/// every member it finds, and a stale one makes the frozen lockfile look out
/// of date.
@Test func javaScriptInstallsSeeOnlyTheCheckoutsCurrentMembers() async throws {
    let base = FilePath(
        FileManager.default.temporaryDirectory
            .appendingPathComponent("rn-js-workspace-\(UUID().uuidString)").path)
    defer { try? FileManager.default.removeItem(atPath: base.string) }
    let root = base.appending("react-native")
    let cacheRoot = base.appending("cache")
    func write(_ relative: String, _ contents: String) throws {
        let path = root.appending(relative)
        try FileManager.default.createDirectory(
            atPath: path.removingLastComponent().string, withIntermediateDirectories: true)
        try contents.write(toFile: path.string, atomically: true, encoding: .utf8)
    }
    try write(
        "package.json", #"{"name":"root","workspaces":["packages/*","test-apps/*"]}"#)
    try write("bun.lock", "{}")
    try write("packages/app/package.json", #"{"name":"app"}"#)
    try write("test-apps/list/package.json", #"{"name":"list"}"#)
    try write("test-apps/text/package.json", #"{"name":"text"}"#)
    try write("patches/old.patch", "old")

    let task = try ReactNativeColliderRecipe.installJavaScriptDependencies(
        root: root, cacheRoot: cacheRoot, environment: [:]
    ).task
    let action = try #require(task.action)
    let workspace = ReactNativeColliderRecipe.javaScriptWorkspace(cacheRoot: cacheRoot)
    let seen = Mutex<[String]>([])
    func install() async throws {
        try await action.execute(
            in: ActionContext(
                files: ColliderRuntime().actionFileSystem(),
                cancellation: ActionCancellation {},
                logger: ActionLogger { _ in },
                commands: ActionCommandExecutor { _ in
                    let manifests =
                        FileManager.default.enumerator(atPath: workspace.string)?
                        .compactMap { $0 as? String }
                        .filter { $0.hasSuffix("package.json") || $0.hasPrefix("patches/") }
                        .sorted() ?? []
                    seen.withLock { $0 = manifests }
                    return CommandResult(status: 0)
                },
                downloads: ActionDownloader { _, _ in }))
    }

    try await install()
    #expect(
        seen.withLock { $0 } == [
            "package.json", "packages/app/package.json", "patches/old.patch",
            "test-apps/list/package.json", "test-apps/text/package.json",
        ])

    try FileManager.default.removeItem(atPath: root.appending("test-apps/text").string)
    try FileManager.default.removeItem(atPath: root.appending("patches/old.patch").string)
    try write("patches/new.patch", "new")
    try await install()
    #expect(
        seen.withLock { $0 } == [
            "package.json", "packages/app/package.json", "patches/new.patch",
            "test-apps/list/package.json",
        ])
}
