import ColliderCore
import ColliderRuntime
import Foundation
import SystemPackage
import Testing

private func requirements(
    effects: [ActionEffect],
    workspaces: [ActionPersistentWorkspaceEffect] = [],
    network: ActionNetworkAccess = .none
) -> ActionRequirements {
    ActionRequirements(
        effects: effects,
        persistentWorkspaceEffects: workspaces,
        networkAccess: network,
        executionPlatform: .linuxX86_64Native,
        artifactTarget: .linuxX86_64)
}

private let sandbox = BubblewrapSandbox(
    executable: "/usr/bin/bwrap",
    workspaceRoot: "/store/workspaces")

private func command(_ arguments: [String]) -> CommandSpec {
    CommandSpec(
        executable: .named("sh"),
        arguments: arguments,
        workingDirectory: "/work/checkout",
        environment: [:])
}

@Test func sandboxBindsReadsReadOnlyAndEveryOtherEffectWritable() {
    let declared = requirements(effects: [
        ActionEffect(.read, scope: .checkout("/work/checkout")),
        ActionEffect(.readWrite, scope: .output("/store/out")),
        ActionEffect(.write, scope: .scratch("/store/scratch/build")),
    ])
    let existing: Set<FilePath> = ["/work/checkout", "/store/out", "/store/scratch"]
    let mounts = sandbox.mounts(for: declared) { existing.contains($0) }

    #expect(
        mounts == [
            .init(source: "/store/out", target: "/store/out", writable: true),
            .init(source: "/store/scratch", target: "/store/scratch", writable: true),
            .init(source: "/work/checkout", target: "/work/checkout", writable: false),
        ])
    #expect(
        sandbox.preparedDirectories(for: declared) { existing.contains($0) }
            == ["/store/scratch"])
}

@Test func sandboxSharesTheNetworkOnlyWithDeclaredAccess() {
    let offline = sandbox.arguments(
        for: command(["-c", "true"]),
        requirements: requirements(effects: []),
        exists: { _ in true })
    let online = sandbox.arguments(
        for: command(["-c", "true"]),
        requirements: requirements(effects: [], network: .contentAddressed),
        exists: { _ in true })

    #expect(offline.contains("--unshare-all"))
    #expect(!offline.contains("--share-net"))
    #expect(online.contains("--share-net"))
    #expect(Array(offline.suffix(4)) == ["--", "sh", "-c", "true"])
    #expect(offline.contains("/work/checkout"))
}

@Test func persistentWorkspacesAreDirectoriesKeyedByIdentity() {
    func workspace(role: String) -> PersistentWorkspaceDeclaration {
        PersistentWorkspaceDeclaration(
            identity: PersistentWorkspaceIdentity(
                key: "swiftpm", artifactTarget: .linuxX86_64, role: role),
            capacityBytes: 1_024)
    }
    let build = workspace(role: "build")
    let declared = requirements(
        effects: [],
        workspaces: [
            ActionPersistentWorkspaceEffect(workspace: build, target: "/build", access: .readWrite)
        ])

    #expect(sandbox.directory(for: build) == sandbox.directory(for: workspace(role: "build")))
    #expect(sandbox.directory(for: build) != sandbox.directory(for: workspace(role: "cache")))
    #expect(sandbox.directory(for: build).removingLastComponent() == "/store/workspaces")
    #expect(
        sandbox.mounts(for: declared) { _ in true }
            == [.init(source: sandbox.directory(for: build), target: "/build", writable: true)])
    #expect(
        sandbox.preparedDirectories(for: declared) { _ in true }
            == [sandbox.directory(for: build)])
}

#if os(Linux)
private struct SandboxedCommandAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        func encode(into encoder: inout IdentityEncoder) { encoder.append("sandboxed") }
    }

    static let kind: ActionKind = "fixture.sandboxed-command"

    let identity = Identity()
    let requirements: ActionRequirements
    let script: String
    let checkout: FilePath

    func execute(in context: ActionContext) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .named("sh"),
                arguments: ["-c", script],
                workingDirectory: checkout,
                environment: ["PATH": "/usr/bin:/bin"],
                output: .captured(limit: 4_096)))
        guard result.succeeded else {
            throw FixtureFailure(output: result.standardOutput)
        }
    }

    struct FixtureFailure: Error { let output: String }
}

@Test func sandboxedCommandsWriteOnlyWhatTheyDeclareAndReachNoNetwork() async throws {
    let root = FilePath(
        FileManager.default.temporaryDirectory
            .appendingPathComponent("collider-sandbox-\(UUID().uuidString)").path)
    defer { try? FileManager.default.removeItem(atPath: root.string) }
    let checkout = root.appending("checkout")
    let output = root.appending("out")
    let undeclared = root.appending("undeclared")
    for directory in [checkout, undeclared] {
        try FileManager.default.createDirectory(
            atPath: directory.string, withIntermediateDirectories: true)
    }
    let runtime = ColliderRuntime(
        downloadCacheRoot: root.appending("downloads"),
        ociConfiguration: .engineDefault,
        sandbox: BubblewrapSandbox(
            executable: "/usr/bin/bwrap",
            workspaceRoot: root.appending("workspaces")))

    try await runtime.execute(
        SandboxedCommandAction(
            requirements: requirements(effects: [
                ActionEffect(.read, scope: .checkout(checkout)),
                ActionEffect(.readWrite, scope: .output(output)),
            ]),
            script: """
                touch '\(output.string)/written' \
                && ! touch '\(checkout.string)/denied' 2>/dev/null \
                && ! touch '\(undeclared.string)/denied' 2>/dev/null \
                && ! touch /usr/denied 2>/dev/null \
                && ! getent hosts github.com
                """,
            checkout: checkout))

    #expect(FileManager.default.fileExists(atPath: output.appending("written").string))
    #expect(!FileManager.default.fileExists(atPath: checkout.appending("denied").string))
    #expect(!FileManager.default.fileExists(atPath: undeclared.appending("denied").string))
}
#endif
