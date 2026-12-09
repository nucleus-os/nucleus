import ColliderCore
import ColliderRuntime
import ColliderTesting
import CoreColliderRecipe
import Foundation
import SystemPackage
import Testing

@Test func skiaDependencyParsingIgnoresNestedConditionalURLs() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-skia-deps-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true)
    let deps = directory.appendingPathComponent("DEPS")
    try Data(
        """
        deps = {
          "third_party/externals/example": "https://example.com/example.git@1111111111111111111111111111111111111111",
          "conditional": {
            "url": "https://private.example.com/internal.git@2222222222222222222222222222222222222222",
          },
        }
        """.utf8
    ).write(to: deps)

    let dependencies = try CoreColliderRecipe.skiaGitDependencies(
        from: FilePath(deps.path))

    #expect(
        dependencies == [
            SkiaGitDependency(
                relativePath: "third_party/externals/example",
                remote: "https://example.com/example.git",
                commit: "1111111111111111111111111111111111111111")
        ])
}

@Test func exactSkiaDependencyValidationDoesNotMutateTheCheckout() async throws {
    let fixture = try makeSkiaDependencyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let headLog = fixture.checkout.appendingPathComponent(".git/logs/HEAD")
    let config = fixture.checkout.appendingPathComponent(".git/config")
    let headLogBefore = try Data(contentsOf: headLog)
    let configBefore = try Data(contentsOf: config)

    try await executeSkiaDependencyAction(
        root: fixture.skia,
        destination: fixture.destination,
        dependency: fixture.dependency)

    #expect(try Data(contentsOf: headLog) == headLogBefore)
    #expect(try Data(contentsOf: config) == configBefore)
}

@Test func trackedSkiaChangesFailBeforeRemoteRepair() async throws {
    let fixture = try makeSkiaDependencyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try Data("modified\n".utf8).write(
        to: fixture.checkout.appendingPathComponent("tracked.txt"))
    let originalRemote = try runGit(
        ["-C", fixture.checkout.path, "remote", "get-url", "origin"])
    let mismatched = SkiaGitDependency(
        relativePath: fixture.dependency.relativePath,
        remote: "file://" + fixture.root.appendingPathComponent("replacement.git").path,
        commit: fixture.dependency.commit)

    await #expect(throws: (any Error).self) {
        try await executeSkiaDependencyAction(
            root: fixture.skia,
            destination: fixture.destination,
            dependency: mismatched)
    }

    #expect(
        try runGit(["-C", fixture.checkout.path, "remote", "get-url", "origin"])
            == originalRemote)
}

@Test func androidHostValidationChecksELFAndKotlinJNIContracts() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-android-host-validation-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }

    let library = directory.appendingPathComponent("libnucleus-android.so")
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true)
    try Data("fixture".utf8).write(to: library)

    let kotlin = directory.appendingPathComponent(
        "android/nucleus/src/main/kotlin/dev/nucleus/android/NucleusNative.kt")
    try FileManager.default.createDirectory(
        at: kotlin.deletingLastPathComponent(),
        withIntermediateDirectories: true)
    try Data(
        "object NucleusNative { external fun frame() }\n".utf8
    ).write(to: kotlin)

    let readelf = directory.appendingPathComponent(
        "ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-readelf")
    try FileManager.default.createDirectory(
        at: readelf.deletingLastPathComponent(),
        withIntermediateDirectories: true)
    let thunks = (0..<20).map {
        "1: 0 FUNC GLOBAL DEFAULT 1 "
            + "Java_dev_nucleus_android_AndroidHost__thunk\($0)"
    }.joined(separator: "\\n")
    try Data(
        """
        #!/bin/sh
        case "$1" in
          -h) printf '  Machine: AArch64\\n' ;;
          -d) printf 'NEEDED [libandroid.so]\\nNEEDED [libvulkan.so]\\nNEEDED [libSwiftJava.so]\\n' ;;
          -Ws) printf '  FUNC GLOBAL DEFAULT JNI_OnLoad\\n  FUNC LOCAL PROTECTED 1 swift_retain\\n  FUNC GLOBAL DEFAULT Java_dev_nucleus_android_NucleusNative_frame\\n\(thunks)\\n' ;;
        esac
        """.utf8
    ).write(to: readelf)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755],
        ofItemAtPath: readelf.path)

    var producerBuilder = TaskBuilder(
        id: TaskID(rawValue: "core.android-host.build"),
        component: ComponentID(rawValue: "core"))
    let libraryArtifact: ArtifactReference = try producerBuilder.output(
        "android-library",
        path: FilePath(library.path),
        validation: .regularFile)
    let producer = producerBuilder.build()
    let validation = try CoreColliderRecipe.validateAndroidHost(
        root: FilePath(directory.path),
        library: libraryArtifact,
        ndk: FilePath(directory.appendingPathComponent("ndk").path),
        environment: [
            "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        ])
    // Validation belongs to the Linux role, so it runs here as an action, not
    // through this host's plan.
    #expect(validation.task.dependencies == [producer.id])
    let runtime = ColliderRuntime()
    let execution = try await recordActionExecution(
        validation.task.action,
        files: runtime.actionFileSystem(),
        commandResult: { try await runtime.execute($0) })
    #expect(!execution.commands.isEmpty)
}

private struct SkiaDependencyFixture {
    let root: URL
    let skia: URL
    /// Where the checkouts are written, which is not the tree DEPS came from.
    let destination: URL
    let checkout: URL
    let dependency: SkiaGitDependency
}

private func makeSkiaDependencyFixture() throws -> SkiaDependencyFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-skia-fast-path-\(UUID().uuidString)")
    let remote = root.appendingPathComponent("remote")
    let skia = root.appendingPathComponent("skia")
    let destination = root.appendingPathComponent("materialized")
    let checkout = destination.appendingPathComponent(
        "third_party/externals/example")
    try FileManager.default.createDirectory(
        at: remote,
        withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: skia,
        withIntermediateDirectories: true)
    try Data("deps = {}\n".utf8).write(to: skia.appendingPathComponent("DEPS"))
    _ = try runGit(["init", remote.path])
    try Data("tracked\n".utf8).write(to: remote.appendingPathComponent("tracked.txt"))
    _ = try runGit(["-C", remote.path, "add", "tracked.txt"])
    _ = try runGit([
        "-C", remote.path,
        "-c", "user.name=Collider Tests",
        "-c", "user.email=collider@example.invalid",
        "commit", "-m", "fixture",
    ])
    _ = try runGit([
        "-C", remote.path,
        "-c", "user.name=Collider Tests",
        "-c", "user.email=collider@example.invalid",
        "tag", "-a", "fixture", "-m", "fixture",
    ])
    let pinnedObject = try runGit([
        "-C", remote.path, "rev-parse", "refs/tags/fixture",
    ])
    try FileManager.default.createDirectory(
        at: checkout.deletingLastPathComponent(),
        withIntermediateDirectories: true)
    // DEPS names remotes by URL, so the fixture's checkout is cloned from one.
    let remoteURL = "file://" + remote.path
    _ = try runGit(["clone", remoteURL, checkout.path])
    return SkiaDependencyFixture(
        root: root,
        skia: skia,
        destination: destination,
        checkout: checkout,
        dependency: SkiaGitDependency(
            relativePath: "third_party/externals/example",
            remote: remoteURL,
            commit: pinnedObject))
}

private func executeSkiaDependencyAction(
    root: URL,
    destination: URL,
    dependency: SkiaGitDependency
) async throws {
    try writeSkiaDEPS(
        [(dependency.relativePath, "\(dependency.remote)@\(dependency.commit)")],
        to: root)
    let runtime = ColliderRuntime()
    do {
        _ = try await runtime.execute(
            MaterializeSkiaDependenciesAction(
                skia: FilePath(root.path),
                destination: FilePath(destination.path),
                environment: ProcessInfo.processInfo.environment))
        await runtime.shutdown()
    } catch {
        await runtime.shutdown()
        throw error
    }
}

/// Writes a DEPS file naming each path at its pinned remote, in the layout the
/// recipe parses.
private func writeSkiaDEPS(_ entries: [(String, String)], to skia: URL) throws {
    let lines = entries.map { "  \"\($0.0)\": \"\($0.1)\"," }
    try Data(("deps = {\n" + lines.joined(separator: "\n") + "\n}\n").utf8)
        .write(to: skia.appendingPathComponent("DEPS"))
}

private func runGit(_ arguments: [String]) throws -> String {
    let process = Process()
    let output = Pipe()
    let diagnostics = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = diagnostics
    try process.run()
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    let diagnosticBytes = diagnostics.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw CocoaError(
            .fileReadUnknown,
            userInfo: [
                NSDebugDescriptionErrorKey: String(decoding: diagnosticBytes, as: UTF8.self)
            ])
    }
    return String(decoding: bytes, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The source root is built where Collider writes, so a clean checkout that
/// has none of the ignored paths DEPS names still yields a root holding every
/// one of them.
@Test func skiaSourceViewLinksTheCheckoutAndDependencies() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-skia-view-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let skia = directory.appendingPathComponent("skia")
    for path in ["src/core", "include", "third_party/libpng", "agents/skills", ".git"] {
        try FileManager.default.createDirectory(
            at: skia.appendingPathComponent(path),
            withIntermediateDirectories: true)
    }
    for path in [
        "BUILD.gn", "DEPS", "src/core/SkCanvas.cpp", "third_party/libpng/BUILD.gn",
        "agents/skills/SKILL.md",
    ] {
        try Data("x".utf8).write(to: skia.appendingPathComponent(path))
    }
    let view = FilePath(directory.appendingPathComponent("view").path)
    let dependencies = FilePath("/materialized/skia")
    let pin = "https://example.com/x.git@" + String(repeating: "1", count: 40)
    try writeSkiaDEPS(
        ["third_party/externals/libpng", "buildtools", "agents/shared"].map { ($0, pin) },
        to: skia)
    let action = AssembleSkiaSourceViewAction(
        skia: FilePath(skia.path),
        dependencies: dependencies,
        view: view)
    let files = ColliderRuntime().actionFileSystem()
    try await action.execute(
        in: ActionContext(
            files: files,
            cancellation: ActionCancellation {},
            logger: ActionLogger { _ in },
            commands: ActionCommandExecutor { _ in CommandResult(status: 1) },
            downloads: ActionDownloader { _, _ in }))
    try action.validateOutputs(using: files)

    func link(_ relative: String) throws -> String {
        try FileManager.default.destinationOfSymbolicLink(
            atPath: view.appending(relative).string)
    }
    #expect(try link("src") == "\(skia.path)/src")
    #expect(try link("BUILD.gn") == "\(skia.path)/BUILD.gn")
    #expect(try link("buildtools") == "/materialized/skia/buildtools")
    #expect(
        try link("third_party/externals")
            == "/materialized/skia/third_party/externals")
    #expect(
        try link("third_party/libpng/BUILD.gn") == "\(skia.path)/third_party/libpng/BUILD.gn")
    #expect(
        try FileManager.default.attributesOfItem(
            atPath: view.appending("third_party/libpng").string)[.type] as? FileAttributeType
            == .typeDirectory)
    #expect(try link("agents/shared") == "/materialized/skia/agents/shared")
    #expect(try link("agents/skills/SKILL.md") == "\(skia.path)/agents/skills/SKILL.md")
    #expect(
        !FileManager.default.fileExists(atPath: view.appending(".git").string))

    try writeSkiaDEPS([("buildtools", pin), ("buildtools/vendored", pin)], to: skia)
    let nested = AssembleSkiaSourceViewAction(
        skia: FilePath(skia.path),
        dependencies: dependencies,
        view: view)
    await #expect(throws: (any Error).self) {
        try await nested.execute(
            in: ActionContext(
                files: files,
                cancellation: ActionCancellation {},
                logger: ActionLogger { _ in },
                commands: ActionCommandExecutor { _ in CommandResult(status: 1) },
                downloads: ActionDownloader { _, _ in }))
    }
}

/// A local export's version is above every published one and differs whenever
/// its contents do.
@Test func macOSSDKSnapshotVersionsFollowTheirContents() {
    let first = PublishSDKSnapshotAction.version(
        tree: "4b825dc642cb6eb9a060e54bf8d69288fbee4904")
    #expect(first == "0.9999.1266834886")
    #expect(PublishSDKSnapshotAction.version(tree: "ffffffff00") == "0.9999.4294967295")
    #expect(first != PublishSDKSnapshotAction.version(tree: "4b825dc7"))
}

/// The site documents what the products re-export on macOS, each module under
/// its own name, and converts dependencies first so links between modules
/// resolve. A re-export of a module the facade does not depend on on macOS is
/// one macOS does not build, and is not documented.
@Test func macOSSDKDocsDocumentTheReexportedModulesInDependencyOrder() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("sdk-docs-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    func write(_ text: String, _ relative: String) throws {
        let url = directory.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    try write(
        "@_exported import UI\n#if os(macOS)\n  @_exported import Metal2D\n#endif\n"
            + "#if os(Linux)\n@_exported import DmaBuf\n#endif\n",
        "Facade/F.swift")
    try write("public struct Buffer {}\n", "DmaBuf/D.swift")
    try write("@_exported public import Types\nimport Hidden\n", "UI/UI.swift")
    try write("public struct Rect {}\n", "Types/Types.swift")
    try write("public struct Hidden {}\n", "Hidden/Hidden.swift")
    try write("@_exported import UI\n", "Metal2D/M.swift")
    let root = FilePath(directory.path)
    let sources = ["Facade", "UI", "Types", "Hidden", "Metal2D", "DmaBuf"].map {
        SDKPackageTree.Source(name: $0, path: root.appending($0))
    }
    let action = BuildMacOSSDKDocsAction(
        snapshot: root.appending("snapshot"), sources: sources,
        productTargets: ["Facade"],
        dependencies: [
            "Facade": ["Metal2D", "UI"], "Metal2D": ["UI"], "UI": ["Hidden", "Types"],
        ],
        workspace: root.appending("docs"))

    let modules = try action.documentedModules(files: ColliderRuntime().actionFileSystem())
    #expect(modules == ["Metal2D", "Types", "UI"])
    #expect(try action.conversionOrder(of: modules) == ["Types", "UI", "Metal2D"])
    #expect(action.transitiveDependencies(of: "Metal2D") == ["Hidden", "Types", "UI"])
    #expect(BuildMacOSSDKDocsAction.reexports(in: "// @_exported import Nope\n") == [])
}

/// A release names each Skia archive by URL and checksum, so SwiftPM resolves
/// the published tag with nothing but the network; the tree and zips are what
/// the publisher uploads unchanged. Package dependencies are required from the
/// versions the monorepo resolves.
@Test func sdkReleaseNamesEachSkiaAssetByURLAndChecksum() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-sdk-release-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    func write(_ text: String, _ relative: String) throws {
        let url = directory.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    try write("public struct Nucleus {}\n", "src/Nucleus/Nucleus.swift")
    try write("// tracy\n", "tracy/Tracy.hpp")
    try write("# SDK\n", "package-files/README.md")
    try write("guide\n", "package-files/skills/nucleus-sdk/SKILL.md")
    try write("{}\n", "package-files/.claude-plugin/plugin.json")
    try write("zip", "build/NucleusSkia.xcframework.zip")
    let digest = String(repeating: "ab", count: 32)
    try write(digest + "\n", "build/NucleusSkia.xcframework.zip.sha256")
    try write("linux", "build/NucleusSkiaLinux.artifactbundle.zip")
    let linuxDigest = String(repeating: "cd", count: 32)
    try write(linuxDigest + "\n", "build/NucleusSkiaLinux.artifactbundle.zip.sha256")
    try write("site", "docs/site.tar.gz")
    try write(
        """
        {"pins": [{"identity": "swift-system", "kind": "remoteSourceControl",
          "location": "https://github.com/apple/swift-system.git",
          "state": {"revision": "abc", "version": "1.9.0"}}], "version": 3}
        """, "Package.resolved")

    let root = FilePath(directory.path)
    let output = root.appending("release")
    let action = AssembleSDKReleaseAction(
        tree: SDKPackageTree(
            sources: [.init(name: "Nucleus", path: root.appending("src/Nucleus"))],
            tracyHeaders: root.appending("tracy"),
            packageFiles: root.appending("package-files"),
            resolved: root.appending("Package.resolved"), packages: ["swift-system"]),
        targetDeclarations: [".target(name: \"Nucleus\", dependencies: [])"],
        binaries: [
            .init(
                name: "NucleusSkia", zip: root.appending("build/NucleusSkia.xcframework.zip"),
                checksum: root.appending("build/NucleusSkia.xcframework.zip.sha256")),
            .init(
                name: "NucleusSkiaLinux",
                zip: root.appending("build/NucleusSkiaLinux.artifactbundle.zip"),
                checksum: root.appending("build/NucleusSkiaLinux.artifactbundle.zip.sha256")),
        ],
        docs: root.appending("docs/site.tar.gz"), output: output)
    let files = ColliderRuntime().actionFileSystem()
    let context = ActionContext(
        files: files,
        cancellation: ActionCancellation {},
        logger: ActionLogger { _ in },
        commands: ActionCommandExecutor { _ in CommandResult(status: 1) },
        downloads: ActionDownloader { _, _ in })
    try await action.execute(in: context)
    try action.validateOutputs(using: files)

    let manifest = try String(
        contentsOfFile: output.appending("package/Package.swift").string, encoding: .utf8)
    let tag = AssembleSDKReleaseAction.binaryTag(checksums: [digest, linuxDigest])
    #expect(tag.hasPrefix("nucleus-skia-") && tag.count == "nucleus-skia-".count + 16)
    let base = "https://github.com/nucleus-os/nucleus-sdk/releases/download/\(tag)/"
    #expect(
        manifest.contains(
            ".binaryTarget(name: \"NucleusSkia\", url: \"\(base)NucleusSkia.xcframework.zip\", "
                + "checksum: \"\(digest)\")"))
    #expect(
        manifest.contains(
            ".binaryTarget(name: \"NucleusSkiaLinux\", "
                + "url: \"\(base)NucleusSkiaLinux.artifactbundle.zip\", checksum: \"\(linuxDigest)\")"
        ))
    #expect(!manifest.contains("path: \"NucleusSkia.xcframework\""))
    #expect(
        manifest.contains(
            ".package(url: \"https://github.com/apple/swift-system.git\", from: \"1.9.0\")"))
    #expect(manifest.contains(".target(name: \"Nucleus\", dependencies: [])"))
    #expect(
        FileManager.default.fileExists(
            atPath: output.appending("package/Sources/Nucleus/Nucleus.swift").string))
    #expect(
        FileManager.default.fileExists(
            atPath: output.appending("package/Sources/TracyBridge/tracy-public/Tracy.hpp").string))
    #expect(
        try String(contentsOfFile: output.appending("package/README.md").string, encoding: .utf8)
            == "# SDK\n")
    #expect(
        try String(
            contentsOfFile: output.appending("package/skills/nucleus-sdk/SKILL.md").string,
            encoding: .utf8) == "guide\n")
    #expect(
        try Data(
            contentsOf: URL(fileURLWithPath: output.appending("NucleusSkia.xcframework.zip").string)
        )
            == Data("zip".utf8))
    let record = try JSONDecoder().decode(
        AssembleSDKReleaseAction.Record.self,
        from: Data(contentsOf: URL(fileURLWithPath: output.appending("release.json").string)))
    #expect(record.binaryTag == tag)
    #expect(
        record.packageEntries == [
            ".claude-plugin", "Package.swift", "README.md", "Sources", "skills",
        ])
    #expect(record.docsVersionPlaceholder == "NUCLEUS-SDK-VERSION")
    #expect(
        try String(contentsOfFile: output.appending("docs.tar.gz").string, encoding: .utf8)
            == "site")
    #expect(
        record.assets == [
            .init(name: "NucleusSkia.xcframework.zip", checksum: digest),
            .init(name: "NucleusSkiaLinux.artifactbundle.zip", checksum: linuxDigest),
        ])
    #expect(record.repository == "nucleus-os/nucleus-sdk")

    // Re-running replaces the bundle rather than merging into it.
    try await action.execute(in: context)
    try write("not a digest\n", "build/NucleusSkia.xcframework.zip.sha256")
    await #expect(throws: (any Error).self) { try await action.execute(in: context) }
}

@Test func macOSSDKDocsCountDocumentedPublicSymbols() throws {
    let graph = """
        {"symbols": [
          {"accessLevel": "public", "identifier": {"precise": "s:A"}, "docComment": {"lines": []}},
          {"accessLevel": "open", "identifier": {"precise": "s:B"}},
          {"accessLevel": "public", "identifier": {"precise": "s:C::SYNTHESIZED::s:D"}},
          {"accessLevel": "internal", "identifier": {"precise": "s:E"}, "docComment": {"lines": []}}
        ]}
        """
    let coverage = try BuildMacOSSDKDocsAction.coverage(ofSymbolGraph: Array(graph.utf8))
    #expect(coverage == BuildMacOSSDKDocsAction.Coverage(documented: 1, total: 2))
    #expect(
        BuildMacOSSDKDocsAction.coverageReport([
            "NucleusUI": coverage,
            "EngineMath": BuildMacOSSDKDocsAction.Coverage(documented: 3, total: 4),
        ]) == """
            documented public symbols:
              EngineMath  3/4  75%
              NucleusUI  1/2  50%
              all modules  4/6  66%
            """)
}
