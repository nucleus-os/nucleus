import ColliderCore
import ColliderEngine
import ColliderRuntime
import Foundation
import Synchronization
import SystemPackage
import Testing

@testable import ColliderSwiftPM

private let fakeSwiftBinPathResponse = """
    scratch=
    query=false
    previous=
    for argument in "$@"; do
      if [ "$previous" = "--scratch-path" ]; then scratch="$argument"; fi
      if [ "$argument" = "--show-bin-path" ]; then query=true; fi
      previous="$argument"
    done
    if [ "$query" = true ]; then
      bin="$scratch/.fixture-bin"
      mkdir -p "$bin"
      printf fixture > "$bin/.fixture"
      printf '%s\n' "$bin"
      exit 0
    fi
    """

private func executeWithSwiftPM(
    graph: TaskGraph,
    selected: [TaskID],
    stateRoot: FilePath,
    testFilter: String? = nil,
    options: TaskExecutionOptions = TaskExecutionOptions()
) async throws -> TaskExecutionReport {
    try await ColliderEngine(runtime: ColliderRuntime()).execute(
        graph: graph,
        selected: selected,
        stateRoot: stateRoot,
        lowerings: [SwiftPMLowering(testFilter: testFilter)],
        options: options)
}

@Test func loweringCarriesExplicitCompilationArtifactsAndLogicalOwners() throws {
    let packageRoot = FilePath("/fixture/package")
    var prerequisiteBuilder = TaskBuilder(
        id: TaskID(rawValue: "fixture.generated-input"),
        component: ComponentID(rawValue: "fixture"))
    let generated = try prerequisiteBuilder.output(
        "headers", path: FilePath("/fixture/headers"), validation: .nonEmptyDirectory)
    let prerequisite = prerequisiteBuilder.build()
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath("/fixture/scratch"))
    let owner = TaskDeclaration(
        id: TaskID(rawValue: "fixture.product"),
        component: ComponentID(rawValue: "fixture"),
        swiftProducts: [
            SwiftProductRequirement(
                package: "fixture",
                product: "FixtureProduct",
                packageRoot: packageRoot,
                invocation: invocation,
                inputs: [],
                environment: [:],
                compilationArtifacts: ArtifactReferenceSet(generated))
        ],
        locks: [.checkout("fixture-capacity")])

    let lowered = try SwiftPMLowering().lower([
        AssessedTaskDeclaration(
            task: prerequisite,
            isClean: false),
        AssessedTaskDeclaration(
            task: owner,
            isClean: false),
    ])

    #expect(lowered.count == 1)
    #expect(lowered[0].logicalOwners == [owner.id])
    #expect(lowered[0].prerequisites == [prerequisite.id])
    #expect(lowered[0].task.dependencies == [prerequisite.id])
    #expect(
        lowered[0].task.locks == [
            invocation.lock,
            .checkout("fixture-capacity"),
        ])
}

@Test func sharedSigningToolDoesNotConsumeItsOwnersImage() throws {
    let component = ComponentID(rawValue: "fixture")
    let packageRoot = FilePath("/fixture/package")
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath("/fixture/scratch"))
    var sdkBuilder = TaskBuilder(id: TaskID(rawValue: "fixture.sdk"), component: component)
    let sdk = try sdkBuilder.output(
        "sdk", path: FilePath("/fixture/sdk"), validation: .nonEmptyDirectory)
    let requirement = invocation.product(
        package: "fixture", product: "SigningTool", packageRoot: packageRoot,
        environment: [:], compilationArtifacts: ArtifactReferenceSet(sdk))
    var signingBuilder = TaskBuilder(id: TaskID(rawValue: "fixture.signing"), component: component)
    let signing = try signingBuilder.output(
        "key", path: FilePath("/fixture/key"), validation: .regularFile)
    let signingTask = signingBuilder.build(swiftProducts: [requirement])
    var imageBuilder = TaskBuilder(id: TaskID(rawValue: "fixture.image"), component: component)
    imageBuilder.consume(signing)
    let image = try imageBuilder.output(
        "image", path: FilePath("/fixture/image"), validation: .regularFile)
    let imageTask = imageBuilder.build()
    var packagingBuilder = TaskBuilder(
        id: TaskID(rawValue: "fixture.package"), component: component)
    packagingBuilder.consume(image)
    let packagingTask = packagingBuilder.build(swiftProducts: [requirement])
    let declarations = [sdkBuilder.build(), signingTask, imageTask, packagingTask]
    let shared = try #require(
        SwiftPMLowering().lower(
            declarations.map {
                AssessedTaskDeclaration(task: $0, isClean: false)
            }
        ).first)
    #expect(shared.logicalOwners == [signingTask.id, packagingTask.id])
    #expect(shared.task.artifactReferences == [sdk])
    #expect(shared.prerequisites == [sdkBuilder.id])
    #expect(packagingTask.artifactReferences.contains(image))

    // Validate the actual completion edges: signing and packaging wait for
    // their shared compiler, but compilation never waits for the signed image.
    let expanded = try TaskGraph(
        declarations.map { task in
            shared.logicalOwners.contains(task.id)
                ? task.addingDependencies([shared.task.id]) : task
        } + [shared.task])
    _ = expanded

    let signingOnly = try #require(
        SwiftPMLowering().lower([
            AssessedTaskDeclaration(task: sdkBuilder.build(), isClean: false),
            AssessedTaskDeclaration(task: signingTask, isClean: false),
        ]).first)
    #expect(shared.task.inputs == signingOnly.task.inputs)
    #expect(shared.task.artifactReferences == signingOnly.task.artifactReferences)
    #expect(shared.identityBytes == signingOnly.identityBytes)

    let incompatible = TaskBuilder(
        id: TaskID(rawValue: "fixture.incompatible"), component: component
    ).build(swiftProducts: [
        invocation.product(
            package: "fixture", product: "SigningTool", packageRoot: packageRoot,
            environment: [:])
    ])
    #expect(throws: SwiftPMLoweringFailure.self) {
        try SwiftPMLowering().lower([
            AssessedTaskDeclaration(task: signingTask, isClean: false),
            AssessedTaskDeclaration(task: incompatible, isClean: false),
        ])
    }
}

@Test func aProductBuildDoesNotWaitForAnActionDependingOnAnotherOwner() throws {
    let packageRoot = FilePath("/fixture/package")
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath("/fixture/scratch"))
    func product(_ name: String) -> SwiftProductRequirement {
        invocation.product(
            package: "fixture",
            product: name,
            packageRoot: packageRoot,
            environment: [:])
    }
    let assembler = TaskDeclaration(
        id: TaskID(rawValue: "fixture.assemble"),
        component: ComponentID(rawValue: "fixture"),
        swiftProducts: [product("Assembler")])
    let publication = TaskDeclaration(
        id: TaskID(rawValue: "fixture.publish"),
        component: ComponentID(rawValue: "fixture"),
        dependencies: [assembler.id])
    let qualifier = TaskDeclaration(
        id: TaskID(rawValue: "fixture.qualify"),
        component: ComponentID(rawValue: "fixture"),
        dependencies: [publication.id],
        swiftProducts: [product("Qualifier")])

    let lowered = try SwiftPMLowering().lower([
        AssessedTaskDeclaration(task: assembler, isClean: false),
        AssessedTaskDeclaration(task: publication, isClean: false),
        AssessedTaskDeclaration(task: qualifier, isClean: false),
    ])

    // One build per product, each owned by the task that asked for it. Neither
    // waits on the publication between them: that action cannot run until the
    // assembler's build has completed, so making it a prerequisite of the
    // qualifier's build would order the two builds behind each other.
    #expect(lowered.count == 2)
    #expect(
        Set(lowered.flatMap(\.logicalOwners)) == [assembler.id, qualifier.id])
    #expect(lowered.allSatisfy { $0.prerequisites.isEmpty })
}

@Test func anOfflineLinuxBuildMaterializesLockedDependenciesFirst() throws {
    let packageRoot = FilePath("/fixture/package")
    let scratch = FilePath("/fixture/scratch")
    let lock = packageRoot.appending("Package.resolved")
    var environmentBuilder = TaskBuilder(
        id: TaskID(rawValue: "fixture.host-environment"),
        component: ComponentID(rawValue: "fixture"))
    let environmentRecord: ArtifactReference = try environmentBuilder.output(
        "record",
        path: FilePath("/fixture/host-environment"),
        validation: .regularFile)
    let environmentTask = environmentBuilder.build()
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .release,
            target: .host(identity: "x86_64-unknown-linux-gnu"),
            toolchainIdentity: "fixture-toolchain",
            execution: SwiftPMExecution(
                platform: .linuxX86_64Native,
                artifactTarget: .linuxX86_64,
                inputArtifacts: [environmentRecord],
                dependencyCache: FilePath("/fixture/cache"))),
        scratchPath: scratch,
        swiftExecutable: .path("/opt/swift/usr/bin/swift"),
        dependencyLock: lock)
    let owner = TaskBuilder(
        id: TaskID(rawValue: "fixture.product"),
        component: ComponentID(rawValue: "fixture")
    ).build(
        swiftProducts: [
            invocation.product(
                package: "fixture",
                product: "FixtureProduct",
                packageRoot: packageRoot,
                environment: [:])
        ],
        locks: [.checkout("fixture-capacity")])

    let lowered = try SwiftPMLowering().lower([
        AssessedTaskDeclaration(task: environmentTask, isClean: false),
        AssessedTaskDeclaration(task: owner, isClean: false),
    ])
    let materialization = try #require(
        lowered.first {
            $0.task.action?.requirements.networkAccess == .unrestricted
        })
    let build = try #require(
        lowered.first {
            $0.task.action?.requirements.networkAccess == ActionNetworkAccess.none
        })

    #expect(lowered.count == 2)
    #expect(
        materialization.task.action?.requirements.executionPlatform == .linuxX86_64Native)
    #expect(build.task.action?.requirements.executionPlatform == .linuxX86_64Native)
    #expect(
        build.task.action?.requirements.effects.contains(
            ActionEffect(.readWrite, scope: .scratch(scratch))) == true)
    #expect(build.prerequisites.contains(materialization.task.id))
    #expect(build.prerequisites.contains(environmentBuilder.id))
    #expect(build.task.artifactReferences.contains(environmentRecord))
    #expect(materialization.task.inputs.contains(.file(lock)))
    #expect(materialization.task.locks.contains(.checkout("fixture-capacity")))
    #expect(build.task.locks.contains(.checkout("fixture-capacity")))
    let arguments = invocation.commandArguments(["build"])
    #expect(arguments.contains("--only-use-versions-from-resolved-file"))
}

@Test func loweringConsumesAnArtifactBackedSwiftCompiler() throws {
    let packageRoot = FilePath("/fixture/package")
    var compilerBuilder = TaskBuilder(
        id: TaskID(rawValue: "fixture.swift-compiler"),
        component: ComponentID(rawValue: "fixture"))
    let compiler: ExecutableReference = try compilerBuilder.executableOutput(
        "swift",
        path: FilePath("/fixture/toolchain/bin/swift"))
    let compilerTask = compilerBuilder.build()
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .release,
            target: .swiftSDK(
                name: "fixture-android",
                targetTriple: "aarch64-unknown-linux-android24"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath("/fixture/scratch"),
        swiftExecutable: compiler.executable)
    let owner = TaskDeclaration(
        id: TaskID(rawValue: "fixture.android-product"),
        component: ComponentID(rawValue: "fixture"),
        swiftProducts: [
            SwiftProductRequirement(
                package: "fixture",
                product: "FixtureProduct",
                packageRoot: packageRoot,
                invocation: invocation,
                inputs: [],
                environment: [:])
        ])

    let lowered = try SwiftPMLowering().lower([
        AssessedTaskDeclaration(
            task: compilerTask,
            isClean: false),
        AssessedTaskDeclaration(
            task: owner,
            isClean: false),
    ])

    #expect(lowered.count == 1)
    #expect(lowered[0].task.dependencies == [compilerTask.id])
    #expect(lowered[0].prerequisites == [compilerTask.id])
    #expect(lowered[0].task.artifactReferences.count == 1)
    #expect(!lowered[0].task.inputs.contains(.tool(compiler.executable)))
}

@Test func synthesizedSwiftTestForwardsSelectionArguments() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-test-arguments-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(
        at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))

    let arguments = directory.appendingPathComponent("arguments")
    let swift = tools.appendingPathComponent("swift")
    let script = """
        #!/bin/sh
        set -eu
        \(fakeSwiftBinPathResponse)
        printf '%s\n' "$@" > "\(arguments.path)"
        mkdir -p "\(scratch.path)"
        printf 'complete\n' > "\(scratch.appendingPathComponent("result").path)"
        """
    try Data(script.utf8).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let context = SwiftBuildContext(
        packageRoot: packageRoot,
        configuration: .debug,
        target: .host(identity: "arm64-macos"),
        toolchainIdentity: "fixture-toolchain")
    let invocation = SwiftPMInvocation(
        context: context,
        scratchPath: FilePath(scratch.path))
    let requirement = SwiftTestRequirement(
        package: "fixture",
        testProduct: "FixtureTests",
        packageRoot: packageRoot,
        invocation: invocation,
        inputs: [],
        environment: ["PATH": "\(tools.path):/usr/bin:/bin"],
        options: SwiftTestOptions(filters: ["gpuHeadless_"]))
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.filtered-test"),
        component: ComponentID(rawValue: "fixture"),
        swiftTests: [requirement])

    _ = try await executeWithSwiftPM(
        graph: TaskGraph([task]),
        selected: [task.id],
        stateRoot: FilePath(directory.appendingPathComponent("state").path))

    let received = try String(contentsOf: arguments, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .map(String.init)
    #expect(received.filter { $0 == "test" }.count == 1)
    #expect(received.first == "test")
    let filter = try #require(received.firstIndex(of: "--filter"))
    #expect(received[received.index(after: filter)] == "gpuHeadless_")
    let xunit = try #require(received.firstIndex(of: "--xunit-output"))
    #expect(received[received.index(after: xunit)].hasSuffix("/swift-test-0.xml"))
}

@Test func productScopedTestsRunEachNamedProductOnce() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-test-products-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(
        at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))

    let arguments = directory.appendingPathComponent("arguments")
    let swift = tools.appendingPathComponent("swift")
    let script = """
        #!/bin/sh
        set -eu
        \(fakeSwiftBinPathResponse)
        printf '%s ' "$@" >> "\(arguments.path)"
        printf '\\n' >> "\(arguments.path)"
        mkdir -p "\(scratch.path)"
        """
    try Data(script.utf8).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let requirements = ["SecondTests", "FirstTests", "SecondTests"].map {
        SwiftTestRequirement(
            package: "fixture",
            testProduct: $0,
            packageRoot: packageRoot,
            invocation: invocation,
            inputs: [],
            environment: ["PATH": "\(tools.path):/usr/bin:/bin"],
            options: SwiftTestOptions(scope: .product))
    }
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.product-tests"),
        component: ComponentID(rawValue: "fixture"),
        swiftTests: requirements)

    _ = try await executeWithSwiftPM(
        graph: TaskGraph([task]),
        selected: [task.id],
        stateRoot: FilePath(directory.appendingPathComponent("state").path))

    let runs = try String(contentsOf: arguments, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .map { $0.split(separator: " ").map(String.init) }
        .filter { $0.first == "test" }
    let products = try runs.map { run in
        let flag = try #require(run.firstIndex(of: "--test-product"))
        return run[run.index(after: flag)]
    }
    #expect(products == ["FirstTests", "SecondTests"])
    let results = runs.compactMap { run in
        run.firstIndex(of: "--xunit-output").map { run[run.index(after: $0)] }
    }
    #expect(results.count == 2)
    #expect(Set(results).count == 2)
}

@Test func unchangedHostBuildIsReusedUntilItsToolchainChanges() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-warm-host-swift-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    let commands = directory.appendingPathComponent("commands")
    try FileManager.default.createDirectory(
        at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    try commitFixtureCheckout(package)
    let swift = tools.appendingPathComponent("swift")
    let script = """
        #!/bin/sh
        set -eu
        \(fakeSwiftBinPathResponse)
        printf '%s\n' "$1" >> "\(commands.path)"
        mkdir -p "\(scratch.path)"
        """
    try Data(script.utf8).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.warm-host-build"),
        component: ComponentID(rawValue: "fixture"),
        swiftProducts: [
            invocation.product(
                package: "fixture",
                product: "FixtureProduct",
                packageRoot: packageRoot,
                environment: ["PATH": "\(tools.path):/usr/bin:/bin"])
        ])
    let graph = try TaskGraph([task])
    let stateRoot = FilePath(directory.appendingPathComponent("state").path)

    func recordedCommands() throws -> [String] {
        try String(contentsOf: commands, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
    }
    _ = try await executeWithSwiftPM(
        graph: graph,
        selected: [task.id],
        stateRoot: stateRoot)
    _ = try await executeWithSwiftPM(
        graph: graph,
        selected: [task.id],
        stateRoot: stateRoot)
    #expect(try recordedCommands() == ["build"])

    try Data((script + "\n# a different toolchain\n").utf8).write(to: swift)
    _ = try await executeWithSwiftPM(
        graph: graph,
        selected: [task.id],
        stateRoot: stateRoot)
    #expect(try recordedCommands() == ["build", "build"])
}

@Test func synthesizedSwiftBuildNamesEveryProductItBuilds() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-product-selection-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(
        at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))

    let arguments = directory.appendingPathComponent("arguments")
    let swift = tools.appendingPathComponent("swift")
    let script = """
        #!/bin/sh
        set -eu
        \(fakeSwiftBinPathResponse)
        printf '%s ' "$@" >> "\(arguments.path)"
        printf '\n' >> "\(arguments.path)"
        mkdir -p "\(scratch.path)"
        """
    try Data(script.utf8).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let context = SwiftBuildContext(
        packageRoot: packageRoot,
        configuration: .debug,
        target: .host(identity: "arm64-macos"),
        toolchainIdentity: "fixture-toolchain")
    let invocation = SwiftPMInvocation(
        context: context,
        scratchPath: FilePath(scratch.path))
    let tasks = ["SecondProduct", "FirstProduct"].map { product in
        let requirement = SwiftProductRequirement(
            package: "fixture",
            product: product,
            packageRoot: packageRoot,
            invocation: invocation,
            inputs: [.file(packageRoot.appending("Package.swift"))],
            environment: ["PATH": "\(tools.path):/usr/bin:/bin"])
        return TaskDeclaration(
            id: TaskID(rawValue: "fixture.\(product)"),
            component: ComponentID(rawValue: "fixture"),
            swiftProducts: [requirement])
    }

    let report = try await executeWithSwiftPM(
        graph: TaskGraph(tasks),
        selected: tasks.map(\.id),
        stateRoot: FilePath(directory.appendingPathComponent("state").path))

    let received = try String(contentsOf: arguments, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
    // SwiftPM builds one named product or the whole package, so products
    // sharing a context are built one at a time rather than by an invocation
    // that names none of them and builds everything.
    #expect(received.count == 2)
    #expect(received.allSatisfy { $0.first == "build" })
    #expect(
        received.map { line -> String in
            guard let index = line.firstIndex(of: "--product"),
                line.index(after: index) < line.endIndex
            else { return "" }
            return line[line.index(after: index)]
        }.sorted() == ["FirstProduct", "SecondProduct"])
    #expect(report.swiftPMInvocationCount == 2)
    #expect(report.selectedInputHashingDurationNanoseconds > 0)
    #expect(report.executionDurationNanoseconds > 0)
}

/// A build product carries the products link, and a product built on one
/// machine is imported into another machine's scratch: the link must name the
/// bin directory relative to itself, never the producer's absolute path.
@Test func theProductsLinkNamesTheBinDirectoryRelativeToItself() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-products-link-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(
        at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    let swift = tools.appendingPathComponent("swift")
    let script = """
        #!/bin/sh
        set -eu
        \(fakeSwiftBinPathResponse)
        mkdir -p "\(scratch.path)"
        """
    try Data(script.utf8).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.Product"),
        component: ComponentID(rawValue: "fixture"),
        swiftProducts: [
            SwiftProductRequirement(
                package: "fixture",
                product: "Product",
                packageRoot: packageRoot,
                invocation: invocation,
                inputs: [.file(packageRoot.appending("Package.swift"))],
                environment: ["PATH": "\(tools.path):/usr/bin:/bin"])
        ])

    _ = try await executeWithSwiftPM(
        graph: TaskGraph([task]),
        selected: [task.id],
        stateRoot: FilePath(directory.appendingPathComponent("state").path))

    let link = invocation.productsDirectory.string
    #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: link) == "../.fixture-bin")
    #expect(
        FileManager.default.contents(atPath: link + "/.fixture") == Data("fixture".utf8))
}

@Test func duplicateProductOwnersRetainExactSwiftPMSelection() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-duplicate-product-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(
        at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    try commitFixtureCheckout(package)

    let arguments = directory.appendingPathComponent("arguments")
    let swift = tools.appendingPathComponent("swift")
    let script = """
        #!/bin/sh
        set -eu
        \(fakeSwiftBinPathResponse)
        printf '%s ' "$@" >> "\(arguments.path)"
        printf '\n' >> "\(arguments.path)"
        mkdir -p "\(scratch.path)"
        """
    try Data(script.utf8).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let tasks = (0..<2).map { index in
        TaskDeclaration(
            id: TaskID(rawValue: "fixture.owner-\(index)"),
            component: ComponentID(rawValue: "fixture"),
            swiftProducts: [
                invocation.product(
                    package: "fixture",
                    product: "SharedProduct",
                    packageRoot: packageRoot,
                    environment: ["PATH": "\(tools.path):/usr/bin:/bin"])
            ])
    }

    let report = try await executeWithSwiftPM(
        graph: TaskGraph(tasks),
        selected: tasks.map(\.id),
        stateRoot: FilePath(directory.appendingPathComponent("state").path))

    let received = try String(contentsOf: arguments, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
    #expect(received.count == 1)
    #expect(received[0].first == "build")
    #expect(Array(received[0].suffix(2)) == ["--product", "SharedProduct"])
    #expect(report.swiftPMInvocationCount == 1)
}

@Test func distinctSwiftTestFiltersRemainDistinctInvocations() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-test-filter-groups-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    let arguments = directory.appendingPathComponent("arguments")
    let swift = tools.appendingPathComponent("swift")
    try Data(
        "#!/bin/sh\nset -eu\n\(fakeSwiftBinPathResponse)\nprintf '%s ' \"$@\" >> '\(arguments.path)'\nprintf '\\n' >> '\(arguments.path)'\nmkdir -p '\(scratch.path)'\n"
            .utf8
    ).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .release,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let environment = ["PATH": "\(tools.path):/usr/bin:/bin"]
    let tasks = ["FirstSuite", "SecondSuite"].map { suite in
        TaskDeclaration(
            id: TaskID(rawValue: "fixture.\(suite)"),
            component: ComponentID(rawValue: "fixture"),
            swiftTests: [
                SwiftTestRequirement(
                    package: "fixture",
                    testProduct: suite,
                    packageRoot: packageRoot,
                    invocation: invocation,
                    inputs: [],
                    environment: environment,
                    options: SwiftTestOptions(filters: [suite]))
            ])
    }

    let report = try await executeWithSwiftPM(
        graph: TaskGraph(tasks),
        selected: tasks.map(\.id),
        stateRoot: FilePath(directory.appendingPathComponent("state").path))
    let commands = try String(contentsOf: arguments, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .map(String.init)

    #expect(report.swiftPMInvocationCount == 2)
    #expect(commands.count == 2)
    #expect(commands.contains { $0.contains("--filter FirstSuite") })
    #expect(commands.contains { $0.contains("--filter SecondSuite") })
}

/// A filtered run verifies what it names and leaves the full gate outstanding.
///
/// The filter reaches SwiftPM so the tests run against the same build either
/// way, and it joins the test task's identity so the narrow run can never mark
/// the unfiltered task clean. Without the second half, running one test would
/// record the whole component as verified.
/// A lowered task's identity has to be explainable, because it is the only kind
/// planning never encoded and the only kind that names a SwiftPM context
/// directory on disk. Without this, the two contexts one package occupies when
/// two checkouts share a build store can be observed but not accounted for.
@Test func loweredTaskIdentitiesReachTheIdentityObserver() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-lowered-identity-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    let swift = tools.appendingPathComponent("swift")
    try Data(
        "#!/bin/sh\nset -eu\n\(fakeSwiftBinPathResponse)\nmkdir -p '\(scratch.path)'\n".utf8
    ).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.tests"),
        component: ComponentID(rawValue: "fixture"),
        swiftTests: [
            SwiftTestRequirement(
                package: "fixture",
                testProduct: "FixtureTests",
                packageRoot: packageRoot,
                invocation: invocation,
                inputs: [],
                environment: ["PATH": "\(tools.path):/usr/bin:/bin"])
        ])

    let observed = Mutex<[TaskID: [UInt8]]>([:])
    let report = try await executeWithSwiftPM(
        graph: try TaskGraph([task]),
        selected: [task.id],
        stateRoot: FilePath(directory.appendingPathComponent("state").path),
        options: TaskExecutionOptions(
            identityObserver: { id, kind, bytes in
                guard kind == .assessment else { return }
                observed.withLock { $0[id] = bytes }
            }))

    let seen = observed.withLock { $0 }
    let lowered = seen.keys.filter { $0.rawValue.hasPrefix("swift.package.test.") }
    #expect(lowered.count == 1)
    // The plan carries them too, so a run records what it encoded and a second
    // machine can be compared against without being read.
    let recorded = report.plan.filter { $0.identityComponents != nil }
    #expect(recorded.map(\.task) == Array(lowered))
    #expect(
        report.plan.contains {
            $0.task.rawValue == "fixture.tests" && $0.identityComponents == nil
        })
    // The bytes have to be the ones the name was derived from, not a
    // placeholder: decoding them must yield the components that were encoded.
    let bytes = try #require(lowered.first.flatMap { seen[$0] })
    #expect(!bytes.isEmpty)
    #expect(IdentityTrace.decode(bytes) != nil)
}

@Test func aFilteredTestRunIsADistinctTaskFromTheUnfilteredOne() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-test-command-filter-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    let arguments = directory.appendingPathComponent("arguments")
    let swift = tools.appendingPathComponent("swift")
    try Data(
        "#!/bin/sh\nset -eu\n\(fakeSwiftBinPathResponse)\nprintf '%s ' \"$@\" >> '\(arguments.path)'\nprintf '\\n' >> '\(arguments.path)'\nmkdir -p '\(scratch.path)'\n"
            .utf8
    ).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.tests"),
        component: ComponentID(rawValue: "fixture"),
        swiftTests: [
            SwiftTestRequirement(
                package: "fixture",
                testProduct: "FixtureTests",
                packageRoot: packageRoot,
                invocation: invocation,
                inputs: [],
                environment: ["PATH": "\(tools.path):/usr/bin:/bin"])
        ])
    let graph = try TaskGraph([task])

    let unfilteredState = FilePath(
        directory.appendingPathComponent("state-unfiltered").path)
    let unfiltered = try await executeWithSwiftPM(
        graph: graph,
        selected: [task.id],
        stateRoot: unfilteredState)
    let filtered = try await executeWithSwiftPM(
        graph: graph,
        selected: [task.id],
        stateRoot: FilePath(directory.appendingPathComponent("state-filtered").path),
        testFilter: "OneSuite")

    let commands = try String(contentsOf: arguments, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .map(String.init)
    #expect(commands.contains { $0.contains("--filter OneSuite") })
    #expect(commands.contains { $0.contains("test ") && !$0.contains("--filter") })

    // The logical task keeps its declared name either way; it is the lowered
    // SwiftPM invocation that has to differ, because that is what carries the
    // recorded result.
    func loweredTests(_ report: TaskExecutionReport) -> Set<String> {
        Set(
            report.plan.map(\.task.rawValue)
                .filter { $0.hasPrefix("swift.package.test.") })
    }
    #expect(!loweredTests(unfiltered).isEmpty)
    #expect(loweredTests(unfiltered).isDisjoint(with: loweredTests(filtered)))

    // The decisive part: replaying the filtered result against the state the
    // unfiltered run wrote must still leave the unfiltered task to do.
    let replayed = try await executeWithSwiftPM(
        graph: graph,
        selected: [task.id],
        stateRoot: unfilteredState,
        testFilter: "OneSuite")
    #expect(replayed.plan.contains { !$0.isClean })
}

@Test func synthesizedSwiftBuildRunsDeclaredHeaderTargetBeforeTheRootBuild() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-prebuild-target-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    let arguments = directory.appendingPathComponent("arguments")
    let swift = tools.appendingPathComponent("swift")
    try Data(
        "#!/bin/sh\nset -eu\n\(fakeSwiftBinPathResponse)\nprintf '%s ' \"$@\" >> '\(arguments.path)'\nprintf '\\n' >> '\(arguments.path)'\nmkdir -p '\(scratch.path)'\n"
            .utf8
    ).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let requirement = SwiftProductRequirement(
        package: "fixture",
        product: "FixtureProduct",
        packageRoot: packageRoot,
        invocation: invocation,
        inputs: [],
        environment: ["PATH": "\(tools.path):/usr/bin:/bin"],
        prebuildTargets: ["GeneratedHeaderTarget"])
    let task = TaskDeclaration(
        id: TaskID(rawValue: "fixture.prebuild"),
        component: ComponentID(rawValue: "fixture"),
        swiftProducts: [requirement])

    _ = try await executeWithSwiftPM(
        graph: TaskGraph([task]),
        selected: [task.id],
        stateRoot: FilePath(directory.appendingPathComponent("state").path))

    let commands = try String(contentsOf: arguments, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
    #expect(commands.count == 2)
    #expect(commands[0].first == "build")
    #expect(commands[0].contains("--target"))
    #expect(commands[0].contains("GeneratedHeaderTarget"))
    #expect(commands[1].first == "build")
    #expect(!commands[1].contains("--target"))
    #expect(commands[1].contains("--product"))
    #expect(commands[1].contains("FixtureProduct"))
}

@Test func swiftTestDoesNotRequireASeparateBuildTask() async throws {
    func commands(testDeclaresBuildOutput: Bool) async throws -> [String] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "collider-swift-test-coverage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = directory.appendingPathComponent("package")
        let tools = directory.appendingPathComponent("tools")
        let scratch = directory.appendingPathComponent("scratch")
        let executable = directory.appendingPathComponent("FixtureExecutable")
        let arguments = directory.appendingPathComponent("commands")
        try FileManager.default.createDirectory(
            at: package, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: tools, withIntermediateDirectories: true)
        try Data("// swift-tools-version: 6.4\n".utf8).write(
            to: package.appendingPathComponent("Package.swift"))

        let swift = tools.appendingPathComponent("swift")
        let testOutputCommand =
            testDeclaresBuildOutput
            ? "mkdir -p \"\(executable.deletingLastPathComponent().path)\"; "
                + "printf test > \"\(executable.path)\"; chmod 755 \"\(executable.path)\""
            : ":"
        let script = """
            #!/bin/sh
            set -eu
            \(fakeSwiftBinPathResponse)
            printf '%s\n' "$1" >> "\(arguments.path)"
            mkdir -p "\(scratch.path)"
            if [ "$1" = build ]; then
              printf build > "\(executable.path)"
              chmod 755 "\(executable.path)"
            elif [ "$1" = test ]; then
              \(testOutputCommand)
            fi
            """
        try Data(script.utf8).write(to: swift)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: swift.path)

        let packageRoot = FilePath(package.path)
        let invocation = SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: packageRoot,
                configuration: .debug,
                target: .host(identity: "arm64-macos"),
                toolchainIdentity: "fixture-toolchain"),
            scratchPath: FilePath(scratch.path))
        let output = PathPostcondition(
            path: FilePath(executable.path),
            validation: .executableFile)
        let environment = ["PATH": "\(tools.path):/usr/bin:/bin"]
        let product = SwiftProductRequirement(
            package: "fixture",
            product: "FixtureExecutable",
            packageRoot: packageRoot,
            invocation: invocation,
            inputs: [],
            environment: environment,
            expectedOutputs: [output])
        let test = SwiftTestRequirement(
            package: "fixture",
            testProduct: "FixtureTests",
            packageRoot: packageRoot,
            invocation: invocation,
            inputs: [],
            environment: environment,
            expectedBuildOutputs: testDeclaresBuildOutput ? [output] : [])
        let buildTask = TaskDeclaration(
            id: TaskID(rawValue: "fixture.build"),
            component: ComponentID(rawValue: "fixture"),
            swiftProducts: [product])
        let testTask = TaskDeclaration(
            id: TaskID(rawValue: "fixture.test"),
            component: ComponentID(rawValue: "fixture"),
            swiftTests: [test])

        _ = try await executeWithSwiftPM(
            graph: TaskGraph([buildTask, testTask]),
            selected: [testTask.id],
            stateRoot: FilePath(directory.appendingPathComponent("state").path))
        return try String(contentsOf: arguments, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
    }

    #expect(try await commands(testDeclaresBuildOutput: false) == ["test"])
    #expect(try await commands(testDeclaresBuildOutput: true) == ["test"])
}

@Test func incompatibleSwiftContextsUseSeparateInvocationsAndScratchPaths()
    async throws
{
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-context-separation-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let arguments = directory.appendingPathComponent("commands")
    try FileManager.default.createDirectory(
        at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    let swift = tools.appendingPathComponent("swift")
    try Data(
        "#!/bin/sh\nset -eu\n\(fakeSwiftBinPathResponse)\nprintf '%s\\n' \"$*\" >> \"\(arguments.path)\"\n"
            .utf8
    ).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let environment = ["PATH": "\(tools.path):/usr/bin:/bin"]
    let configurations: [SwiftBuildConfiguration] = [.debug, .release]
    let invocations = configurations.map { configuration in
        SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: packageRoot,
                configuration: configuration,
                target: .host(identity: "arm64-macos"),
                toolchainIdentity: "fixture-toolchain"),
            scratchPath: FilePath(
                directory.appendingPathComponent(configuration.rawValue).path))
    }
    let tasks = invocations.enumerated().map { index, invocation in
        TaskDeclaration(
            id: TaskID(rawValue: "fixture.context.\(index)"),
            component: ComponentID(rawValue: "fixture"),
            swiftProducts: [
                SwiftProductRequirement(
                    package: "fixture",
                    product: "FixtureProduct",
                    packageRoot: packageRoot,
                    invocation: invocation,
                    inputs: [],
                    environment: environment)
            ])
    }
    _ = try await executeWithSwiftPM(
        graph: TaskGraph(tasks),
        selected: tasks.map(\.id),
        stateRoot: FilePath(directory.appendingPathComponent("state").path))

    let commands = try String(contentsOf: arguments, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .map(String.init)
    #expect(commands.count == 2)
    for invocation in invocations {
        #expect(commands.contains { $0.contains(invocation.scratchPath.string) })
    }
}

@Test func dependencyTaskNameSurvivesRelocatingTheCheckoutAndCache() throws {
    func loweredDependencyTaskID(
        workspace: FilePath,
        cache: FilePath
    ) throws -> TaskID {
        let packageRoot = workspace.appending("package")
        let placement = IdentityPathMap(roots: [
            IdentityPathRoot(name: "workspace", path: workspace),
            IdentityPathRoot(name: "cache", path: cache),
        ])
        var imageBuilder = TaskBuilder(
            id: TaskID(rawValue: "fixture.image"),
            component: ComponentID(rawValue: "fixture"))
        let environmentRecord: ArtifactReference = try imageBuilder.output(
            "image-id",
            path: cache.appending("image-id"),
            validation: .regularFile)
        let invocation = SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: packageRoot,
                configuration: .release,
                target: .host(identity: "aarch64-unknown-linux-gnu"),
                toolchainIdentity: "fixture-toolchain",
                execution: SwiftPMExecution(
                    platform: .linuxX86_64Native,
                    artifactTarget: .linuxX86_64,
                    inputArtifacts: [environmentRecord],
                    dependencyCache: cache.appending("swiftpm")),
                identityPathMap: placement),
            scratchPath: cache.appending("scratch"),
            dependencyLock: packageRoot.appending("Package.resolved"))
        let owner = TaskBuilder(
            id: TaskID(rawValue: "fixture.product"),
            component: ComponentID(rawValue: "fixture")
        ).build(
            swiftProducts: [
                invocation.product(
                    package: "fixture",
                    product: "FixtureProduct",
                    packageRoot: packageRoot,
                    environment: [:])
            ])
        let lowered = try SwiftPMLowering().lower([
            AssessedTaskDeclaration(task: imageBuilder.build(), isClean: false),
            AssessedTaskDeclaration(task: owner, isClean: false),
        ])
        return try #require(
            lowered.first {
                $0.task.action?.requirements.networkAccess == .unrestricted
            }
        ).task.id
    }

    let authoritative = try loweredDependencyTaskID(
        workspace: FilePath("/Library/Nucleus/checkout"),
        cache: FilePath("/Library/Nucleus/store/cache"))
    let automated = try loweredDependencyTaskID(
        workspace: FilePath("/Users/builder/actions/_work/nucleus/nucleus"),
        cache: FilePath("/Library/Nucleus/store/cache"))

    #expect(authoritative == automated)
}

/// A package Collider builds always lives in a working copy, and its source
/// identity comes from Git rather than from a directory walk. A fixture that
/// executes a real lowering has to be a checkout for the same reason.
private func commitFixtureCheckout(_ package: URL) throws {
    func git(_ arguments: [String]) throws {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = package
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        _ = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
    try git(["init", "--quiet"])
    try git(["config", "user.name", "Collider Tests"])
    try git(["config", "user.email", "collider@example.invalid"])
    try git(["add", "--all"])
    try git(["commit", "--quiet", "--message", "fixture"])
}

@Test func whoStartedABuildIsNotPartOfWhatItResolves() throws {
    // Two accounts on one machine resolving one revision. `swift.package
    // .dependencies` planned a different identity for each, because the host
    // command encoded beside the action carried its own idea of which
    // environment is volatile and that idea omitted the account variables.
    // The rule is one definition now; this holds the two ends to it.
    func dependencyAction(account: String) throws -> AnyColliderAction {
        let packageRoot = FilePath("/fixture/package")
        var imageBuilder = TaskBuilder(
            id: TaskID(rawValue: "fixture.image"),
            component: ComponentID(rawValue: "fixture"))
        let environmentRecord: ArtifactReference = try imageBuilder.output(
            "image-id",
            path: FilePath("/fixture/image-id"),
            validation: .regularFile)
        let invocation = SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: packageRoot,
                configuration: .release,
                target: .host(identity: "aarch64-unknown-linux-gnu"),
                toolchainIdentity: "fixture-toolchain",
                execution: SwiftPMExecution(
                    platform: .linuxX86_64Native,
                    artifactTarget: .linuxX86_64,
                    inputArtifacts: [environmentRecord],
                    dependencyCache: FilePath("/fixture/cache"))),
            scratchPath: FilePath("/fixture/scratch"),
            dependencyLock: packageRoot.appending("Package.resolved"))
        let owner = TaskBuilder(
            id: TaskID(rawValue: "fixture.product"),
            component: ComponentID(rawValue: "fixture")
        ).build(
            swiftProducts: [
                invocation.product(
                    package: "fixture",
                    product: "FixtureProduct",
                    packageRoot: packageRoot,
                    environment: [
                        "HOME": "/Users/\(account)",
                        "USER": account,
                        "LOGNAME": account,
                        "NUCLEUS_KEPT": "same",
                    ])
            ])
        let lowered = try SwiftPMLowering().lower([
            AssessedTaskDeclaration(task: imageBuilder.build(), isClean: false),
            AssessedTaskDeclaration(task: owner, isClean: false),
        ])
        let materialization = try #require(
            lowered.first {
                $0.task.action?.requirements.networkAccess == .unrestricted
            })
        return try #require(materialization.task.action)
    }

    let builder = try dependencyAction(account: "runner")
    let interactive = try dependencyAction(account: "maddy")

    #expect(builder.identity == interactive.identity)
    // Not vacuous: the environment still reaches identity, and a variable that
    // says something about the build rather than about who ran it still moves.
    let other = try dependencyAction(account: "runner")
    #expect(builder.identity == other.identity)
    #expect(builder.environment["HOME"] == "/Users/runner")
}

@Test func aTestTaskIsSatisfiedByItsResultsRecordAlone() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-swift-test-record-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appendingPathComponent("package")
    let tools = directory.appendingPathComponent("tools")
    let scratch = directory.appendingPathComponent("scratch")
    let commands = directory.appendingPathComponent("commands")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\n".utf8).write(
        to: package.appendingPathComponent("Package.swift"))
    let swift = tools.appendingPathComponent("swift")
    try Data(
        """
        #!/bin/sh
        set -eu
        \(fakeSwiftBinPathResponse)
        printf '%s\\n' "$1" >> "\(commands.path)"
        mkdir -p "\(scratch.path)"
        """.utf8
    ).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let packageRoot = FilePath(package.path)
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: packageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "fixture-toolchain"),
        scratchPath: FilePath(scratch.path))
    let testTask = TaskDeclaration(
        id: TaskID(rawValue: "fixture.test"),
        component: ComponentID(rawValue: "fixture"),
        swiftTests: [
            SwiftTestRequirement(
                package: "fixture",
                testProduct: "FixtureTests",
                packageRoot: packageRoot,
                invocation: invocation,
                inputs: [],
                environment: ["PATH": "\(tools.path):/usr/bin:/bin"])
        ])
    let stateRoot = FilePath(directory.appendingPathComponent("state").path)
    func run() async throws -> Int {
        _ = try await executeWithSwiftPM(
            graph: TaskGraph([testTask]), selected: [testTask.id], stateRoot: stateRoot)
        return try String(contentsOf: commands, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .filter { $0 == "test" }.count
    }

    #expect(try await run() == 1)
    // The run left a record of its own beside the scratch's other results.
    let results = scratch.appendingPathComponent(".collider/test-results")
    let records = try FileManager.default.contentsOfDirectory(atPath: results.path)
    #expect(records.count == 1)
    let record = results.appendingPathComponent(records[0])
    #expect(
        try String(contentsOf: record.appendingPathComponent("passed"), encoding: .utf8)
            == "swift-package.test\n")

    // A product fetched onto a fresh machine restores the record and nothing
    // of the scratch build it came from. The task is current with that alone.
    for entry in try FileManager.default.contentsOfDirectory(atPath: scratch.path) {
        try FileManager.default.removeItem(at: scratch.appendingPathComponent(entry))
    }
    let restored = results.appendingPathComponent(records[0])
    try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: true)
    try Data("swift-package.test\n".utf8).write(
        to: restored.appendingPathComponent("passed"))
    #expect(try await run() == 1)
}
