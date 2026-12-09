import ColliderCore
import Foundation
import SystemPackage

public struct SwiftPMLowering: TaskPlanLowering {
    /// Restricts every test invocation this lowering produces to the tests
    /// whose names match.
    ///
    /// The filter joins the test task's arguments, which already participate in
    /// that task's identity, so a filtered run is a different task from the
    /// unfiltered one and can never record it as satisfied. It reaches SwiftPM
    /// rather than the graph, so the build the tests run against is the same
    /// one either way and no filtered run mints a scratch context of its own.
    /// A test product no name matches is not an error: SwiftPM warns and
    /// succeeds, which is what lets one filter cross several test products.
    private let testFilter: String?

    public init(testFilter: String? = nil) {
        self.testFilter = testFilter
    }

    public func identityAdditions(for task: TaskDeclaration) -> [String] {
        guard let testFilter, !task.swiftTests.isEmpty else { return [] }
        return ["swift-test-filter", testFilter]
    }

    public func lower(
        _ assessed: [AssessedTaskDeclaration]
    ) throws -> [LoweredExecutionTask] {
        let selected = assessed.filter { !$0.isClean }
        let products = selected.flatMap { assessed in
            assessed.task.swiftProducts.map {
                ProductEntry(owner: assessed.task, requirement: $0)
            }
        }
        let tests = selected.flatMap { assessed in
            assessed.task.swiftTests.map {
                TestEntry(owner: assessed.task, requirement: $0)
            }
        }
        let contexts = Set(
            products.map(\.requirement.invocation.context)
                + tests.map(\.requirement.invocation.context)
        )
        return try contexts.sorted {
            $0.identityBytes.lexicographicallyPrecedes($1.identityBytes)
        }.flatMap { context in
            try lower(
                products: products.filter {
                    $0.requirement.invocation.context == context
                },
                tests: tests.filter {
                    $0.requirement.invocation.context == context
                })
        }
    }

    private func lower(
        products: [ProductEntry],
        tests: [TestEntry]
    ) throws -> [LoweredExecutionTask] {
        let groupedTests = Dictionary(grouping: tests) {
            $0.requirement.options
        }.sorted {
            SwiftPMOperation.test($0.key, product: nil).identityArguments
                .lexicographicallyPrecedes(
                    SwiftPMOperation.test($1.key, product: nil).identityArguments)
        }
        let invocation =
            products.first?.requirement.invocation
            ?? tests.first?.requirement.invocation
        let materialization: LoweredTask?
        if let invocation,
            invocation.context.execution.dependencyCache != nil,
            invocation.dependencyLock != nil
        {
            materialization = try dependencyMaterializationTask(
                invocation: invocation,
                environment: dependencyEnvironment(products: products, tests: tests))
        } else {
            materialization = nil
        }
        let dependencyPrerequisites = Set(materialization.map { [$0.task.id] } ?? [])
        var lowered: [LoweredExecutionTask] = []
        if let materialization {
            let logicalOwners = products.map(\.owner) + tests.map(\.owner)
            lowered.append(
                LoweredExecutionTask(
                    task: materialization.task.addingLocks(
                        logicalOwnerLocks(owners: logicalOwners)),
                    attribution: "host:swift-package-dependencies",
                    logicalOwners: Set(logicalOwners.map(\.id)),
                    prerequisites: [],
                    identityBytes: materialization.identityBytes))
        }
        if !products.isEmpty {
            lowered.append(
                contentsOf: try loweredBuilds(
                    products,
                    additionalPrerequisites: dependencyPrerequisites))
        }
        for grouping in groupedTests {
            lowered.append(
                try loweredTest(
                    grouping.value,
                    additionalPrerequisites: dependencyPrerequisites))
        }
        return lowered
    }

    /// One build per product, because SwiftPM builds either one named product
    /// or the entire package. Grouping several products into one invocation
    /// therefore stops naming them and builds everything in the package, which
    /// compiles targets no consumer asked for and drags their dependencies
    /// into the closure with them. Products sharing a scratch path serialize
    /// on the invocation's lock, so the builds remain incremental against one
    /// another.
    private func loweredBuilds(
        _ entries: [ProductEntry],
        additionalPrerequisites: Set<TaskID>
    ) throws -> [LoweredExecutionTask] {
        let grouped = Dictionary(grouping: entries) {
            $0.requirement.qualifiedProduct
        }
        return try grouped.keys.sorted().map { product in
            let group = grouped[product] ?? []
            let owners = group.map(\.owner)
            let lowered = try buildTask(group.map(\.requirement), owners: owners)
            return LoweredExecutionTask(
                task: lowered.task,
                attribution: attribution(
                    group.map { ($0.owner, $0.requirement.qualifiedProduct) }),
                logicalOwners: Set(owners.map(\.id)),
                prerequisites: Set(lowered.task.executionDependencies)
                    .union(additionalPrerequisites),
                identityBytes: lowered.identityBytes)
        }
    }

    private func loweredTest(
        _ tests: [TestEntry],
        additionalPrerequisites: Set<TaskID>
    ) throws -> LoweredExecutionTask {
        let owners = tests.map(\.owner)
        let lowered = try testTask(tests.map(\.requirement), owners: owners)
        return LoweredExecutionTask(
            task: lowered.task,
            attribution: attribution(
                tests.map { ($0.owner, $0.requirement.qualifiedProduct) }),
            logicalOwners: Set(owners.map(\.id)),
            prerequisites: Set(lowered.task.executionDependencies)
                .union(additionalPrerequisites),
            identityBytes: lowered.identityBytes)
    }

    private func dependencyEnvironment(
        products: [ProductEntry],
        tests: [TestEntry]
    ) -> [String: String] {
        let environments =
            products.map(\.requirement.environment)
            + tests.map(\.requirement.environment)
        guard let first = environments.first else { return [:] }
        return first.filter { name, value in
            environments.allSatisfy { $0[name] == value }
        }
    }

    private func dependencyMaterializationTask(
        invocation: SwiftPMInvocation,
        environment: [String: String]
    ) throws -> LoweredTask {
        guard let dependencyCache = invocation.context.execution.dependencyCache,
            let lock = invocation.dependencyLock
        else {
            throw SwiftPMLoweringFailure.invalidDependencyMaterialization
        }
        let marker = invocation.scratchPath.appending(
            ".collider/dependencies-resolved")
        let identity = physicalTaskID(
            role: "dependencies",
            context: invocation.context,
            products: [],
            prebuildTargets: [],
            arguments: [lock.string])
        let hostEnvironment = environment
        let command = CommandSpec(
            executable: invocation.swiftExecutable,
            arguments: [
                "package",
                "--package-path", invocation.context.packageRoot.string,
                "--scratch-path", invocation.scratchPath.string,
                "--cache-path", dependencyCache.string,
                "--only-use-versions-from-resolved-file",
                "resolve",
            ],
            workingDirectory: invocation.context.packageRoot,
            environment: hostEnvironment)
        return LoweredTask(
            task: TaskBuilder(
                id: identity.id,
                component: ComponentID(rawValue: "swift-package")
            ).build(
                inputs: [
                    .file(invocation.context.packageRoot.appending("Package.swift")),
                    .file(lock),
                    .tool(invocation.swiftExecutable),
                ],
                postconditions: [
                    PathPostcondition(path: marker, validation: .regularFile)
                ],
                locks: [
                    invocation.lock,
                    .shared(
                        dependencyCache.appending(
                            ".collider.lock")),
                ],
                assessmentPolicy: .incremental,
                // The checkouts land in this machine's scratch and SwiftPM's
                // cache; the marker alone, fetched elsewhere, would claim them.
                isStorable: false,
                durationEstimationMode: invocation.context.configuration.rawValue,
                action: try AnyColliderAction(
                    SwiftPMDependencyMaterializationAction(
                        command: command,
                        packageRoot: invocation.context.packageRoot,
                        scratchPath: invocation.scratchPath,
                        dependencyCache: dependencyCache,
                        lock: lock,
                        marker: marker,
                        platform: invocation.context.execution.platform))),
            identityBytes: identity.bytes)
    }

    private func attribution(
        _ entries: [(task: TaskDeclaration, product: String)]
    ) -> String {
        entries.map {
            "\($0.task.component.rawValue):\($0.product)"
        }.sorted().joined(separator: ", ")
    }

    /// Names the fields two requirements for one product disagree on. A
    /// lowering group is a set of requirements the graph expected to be
    /// identical, so the useful question on failure is never that they differ
    /// but which producer disagreed and about what. Reporting the field is what
    /// distinguishes two lanes asking for one product under different
    /// invocations from a single lane whose environment is not stable.
    private static func difference(
        between lhs: SwiftProductRequirement,
        and rhs: SwiftProductRequirement
    ) -> String {
        var fields: [String] = []
        if lhs.invocation.context != rhs.invocation.context {
            fields.append("build context")
        }
        if lhs.invocation.scratchPath != rhs.invocation.scratchPath {
            fields.append(
                "scratch path (\(lhs.invocation.scratchPath) "
                    + "vs \(rhs.invocation.scratchPath))")
        }
        if lhs.invocation.swiftExecutable != rhs.invocation.swiftExecutable {
            fields.append("swift executable")
        }
        if lhs.invocation.dependencyLock != rhs.invocation.dependencyLock {
            fields.append("dependency lock")
        }
        if lhs.invocation.sourceGraph != rhs.invocation.sourceGraph {
            fields.append("source graph")
        }
        if Set(lhs.artifactReferences) != Set(rhs.artifactReferences) {
            fields.append("compilation artifacts")
        }
        if lhs.environment != rhs.environment {
            let names = Set(lhs.environment.keys)
                .union(rhs.environment.keys)
                .filter { lhs.environment[$0] != rhs.environment[$0] }
                .sorted()
            fields.append("environment (\(names.joined(separator: ", ")))")
        }
        return fields.joined(separator: "; ")
    }

    private func buildTask(
        _ requirements: [SwiftProductRequirement],
        owners: [TaskDeclaration]
    ) throws -> LoweredTask {
        guard let first = requirements.first else {
            throw SwiftPMLoweringFailure.emptyInvocation
        }
        if let mismatch = requirements.first(where: {
            $0.invocation != first.invocation || $0.environment != first.environment
                || Set($0.artifactReferences) != Set(first.artifactReferences)
        }) {
            throw SwiftPMLoweringFailure.incompatibleBuildContexts(
                product: first.qualifiedProduct,
                detail: Self.difference(between: first, and: mismatch))
        }

        let products = Array(Set(requirements.map(\.qualifiedProduct))).sorted()
        var inputs = [first.invocation.identityInput]
        inputs += first.invocation.context.toolsets.map(ArtifactInput.file)
        for requirement in requirements.sorted(by: {
            $0.qualifiedProduct < $1.qualifiedProduct
        }) {
            for input in requirement.inputs where !inputs.contains(input) {
                inputs.append(input)
            }
        }
        let prebuildTargets = Array(
            Set(requirements.flatMap(\.prebuildTargets))
        ).sorted()
        let identity = physicalTaskID(
            role: "build",
            context: first.invocation.context,
            products: products,
            prebuildTargets: prebuildTargets)
        let requestedProducts = Array(Set(requirements.map(\.product))).sorted()
        guard requestedProducts.count == 1, let requestedProduct = requestedProducts.first
        else {
            throw SwiftPMLoweringFailure.incompatibleBuildContexts(
                product: first.qualifiedProduct,
                detail: "one group names several products: "
                    + requestedProducts.joined(separator: ", "))
        }
        let buildOperation = SwiftPMOperation.buildProduct(requestedProduct)
        var builder = TaskBuilder(
            id: identity.id,
            component: ComponentID(rawValue: "swift-package"))
        for reference in requirements.flatMap(\.artifactReferences) {
            builder.consume(reference)
        }
        return LoweredTask(
            task: builder.build(
                inputs: inputs,
                postconditions: [first.invocation.postcondition]
                    + uniqued(requirements.flatMap(\.expectedOutputs)),
                locks: [first.invocation.lock] + logicalOwnerLocks(owners: owners),
                durationEstimationMode: first.invocation.context.configuration.rawValue,
                action: try swiftPMAction(
                    invocation: first.invocation,
                    environment: first.environment,
                    operations: prebuildTargets.map(SwiftPMOperation.buildTarget)
                        + [buildOperation])
            ),
            identityBytes: identity.bytes)
    }

    private func testTask(
        _ requirements: [SwiftTestRequirement],
        owners: [TaskDeclaration]
    ) throws -> LoweredTask {
        guard let first = requirements.first,
            requirements.allSatisfy({
                $0.invocation == first.invocation
                    && $0.options == first.options
            })
        else {
            throw SwiftPMLoweringFailure.incompatibleTestContexts
        }
        let environments = requirements.map(\.environment)
        let environment = first.environment.filter { name, value in
            environments.allSatisfy { $0[name] == value }
        }
        let testProducts = Array(
            Set(requirements.map(\.qualifiedProduct))
        ).sorted()
        var inputs = [first.invocation.identityInput]
        inputs += first.invocation.context.toolsets.map(ArtifactInput.file)
        for requirement in requirements.sorted(by: {
            $0.qualifiedProduct < $1.qualifiedProduct
        }) {
            for input in requirement.inputs where !inputs.contains(input) {
                inputs.append(input)
            }
        }
        let testOptions = first.options.addingFilter(testFilter)
        let testOperations: [SwiftPMOperation] =
            switch testOptions.scope {
            case .package:
                [.test(testOptions, product: nil)]
            case .product:
                Array(Set(requirements.map(\.testProduct))).sorted().map {
                    .test(testOptions, product: $0)
                }
            }
        let identity = physicalTaskID(
            role: "test",
            context: first.invocation.context,
            products: testProducts,
            prebuildTargets: [],
            arguments: testOperations.flatMap(\.identityArguments))
        var builder = TaskBuilder(
            id: identity.id,
            component: ComponentID(rawValue: "swift-package"))
        for reference in requirements.flatMap(\.artifactReferences) {
            builder.consume(reference)
        }
        // A test task's product is the record of its passing run, in a
        // directory of its own: tasks sharing a scratch never share results.
        // The products link is not part of it. It points into the scratch
        // build of whichever machine ran the tests, and a test task carries
        // none of that build, so a fetched link would point at nothing.
        let results = first.invocation.testResultsDirectory.appending(
            ArtifactDigest.sha256(identity.bytes).hexadecimal)
        let _: ArtifactReference = try builder.output(
            "test-results", path: results, validation: .nonEmptyDirectory)
        return LoweredTask(
            task: builder.build(
                inputs: inputs,
                postconditions: uniqued(requirements.flatMap(\.expectedBuildOutputs)),
                locks: [first.invocation.lock] + logicalOwnerLocks(owners: owners),
                durationEstimationMode: first.invocation.context.configuration.rawValue,
                action: try swiftPMAction(
                    invocation: first.invocation,
                    environment: environment,
                    operations: testOperations,
                    testResults: results)
            ),
            identityBytes: identity.bytes)
    }

    private func logicalOwnerLocks(
        owners: [TaskDeclaration]
    ) -> [TaskLock] {
        var result: [TaskLock] = []
        for lock in owners.flatMap(\.locks) where !result.contains(lock) {
            result.append(lock)
        }
        return result
    }

    private func swiftPMAction(
        invocation: SwiftPMInvocation,
        environment: [String: String],
        operations: [SwiftPMOperation],
        testResults: FilePath? = nil
    ) throws -> AnyColliderAction {
        // On Linux a test process that crashes prints the crashed thread's
        // backtrace to the stage log, so a trap names where it happened;
        // nothing else records it there. `swift test` passes its environment
        // to every tool it starts, and on macOS each of Xcode's tools refuses
        // the setting with a warning per process, while the system already
        // writes a crash report that CI's diagnostics collect. The path is
        // named outright: the test binaries' runtime does not sit beside the
        // toolchain's libexec, where the runtime looks.
        let testProcessEnvironment: [String: String] =
            testResults != nil
                && invocation.context.execution.platform.operatingSystem == .linux
            ? [
                "SWIFT_BACKTRACE":
                    "enable=yes,interactive=no,color=no,threads=crashed,"
                    + "swift-backtrace=/opt/swift/usr/libexec/swift/linux/swift-backtrace"
            ]
            : [:]
        let hostEnvironment = environment.merging(invocation.context.execution.environment) {
            $1
        }
        let processes = operations.enumerated().map { index, operation in
            let results = testResults?.appending("swift-test-\(index).xml")
            return SwiftPMProcess(
                stageName: operation.stageName,
                command: invocation.command(
                    arguments: operation.commandArguments
                        + (results.map { ["--xunit-output", $0.string] } ?? []),
                    workingDirectory: invocation.context.packageRoot,
                    environment: hostEnvironment.merging(testProcessEnvironment) { $1 }
                        .merging(operation.processEnvironment) { $1 }),
                testResults: results)
        }
        let binPathQuery = SwiftPMProcess(
            stageName: "swift-package.products-publication",
            command: invocation.command(
                arguments: ["build", "--show-bin-path"],
                workingDirectory: invocation.context.packageRoot,
                environment: hostEnvironment,
                output: .captured(limit: 64 * 1_024)),
            testResults: nil)
        return try AnyColliderAction(
            SwiftPMAction(
                processes: processes + [binPathQuery],
                packageRoot: invocation.context.packageRoot,
                scratchPath: invocation.scratchPath,
                productsDirectory: invocation.productsDirectory,
                testResultsDirectory: testResults,
                linkedLibraryDirectories: invocation.linkedLibraryDirectories,
                platform: invocation.context.execution.platform,
                artifactTarget: invocation.context.execution.artifactTarget))
    }

    /// The task name a SwiftPM invocation gets.
    ///
    /// A name resolves through the declared placement roots for the same
    /// reason an identity does. A lockfile is named absolutely here, so a
    /// name built from the raw string gives one invocation two names across
    /// two checkouts, and a second checkout then finds no recorded state to
    /// compare against rather than finding state that disagrees.
    /// A lowered task's name and the bytes it was derived from.
    ///
    /// The bytes travel with the name because nothing else can recover them.
    /// A lowered task is created after planning has finished, so the identity
    /// explanation planning collects never sees one, and the directory a
    /// SwiftPM context occupies is named for exactly this digest. Carrying them
    /// out is what lets the identity behind that name be read rather than
    /// inferred.
    struct PhysicalTaskIdentity {
        let id: TaskID
        let bytes: [UInt8]
    }

    /// A lowered task beside the identity bytes its name was derived from.
    struct LoweredTask {
        let task: TaskDeclaration
        let identityBytes: [UInt8]
    }

    private func physicalTaskID(
        role: String,
        context: SwiftBuildContext,
        products: [String],
        prebuildTargets: [String],
        arguments: [String] = []
    ) -> PhysicalTaskIdentity {
        var encoder = IdentityEncoder(identityPathMap: context.identityPathMap)
        encoder.append(bytes: context.identityBytes)
        for product in products {
            encoder.append(product)
        }
        for target in prebuildTargets {
            encoder.append(target)
        }
        for argument in arguments {
            encoder.append(argument: argument)
        }
        return PhysicalTaskIdentity(
            id: TaskID(
                rawValue: "swift.package.\(role).\(ArtifactDigest.sha256(encoder.bytes))"),
            bytes: encoder.bytes)
    }

    private func uniqued<Value: Hashable>(_ values: [Value]) -> [Value] {
        values.reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        }
    }

    private struct ProductEntry {
        let owner: TaskDeclaration
        let requirement: SwiftProductRequirement
    }

    private struct TestEntry {
        let owner: TaskDeclaration
        let requirement: SwiftTestRequirement
    }
}

private struct SwiftPMProcess: Hashable, Sendable {
    let stageName: String
    let command: CommandSpec
    let testResults: FilePath?
}

private enum SwiftPMOperation: Hashable, Sendable {
    case buildProduct(String)
    case buildTarget(String)
    /// A product names the one test product to build and run; without one,
    /// every test product of the package.
    case test(SwiftTestOptions, product: String?)
    case productsPath

    var commandArguments: [String] {
        switch self {
        case .buildProduct(let product): ["build", "--product", product]
        case .buildTarget(let target): ["build", "--target", target]
        case .test(let options, let product):
            Self.testArguments(options, product: product)
        case .productsPath: ["build", "--show-bin-path"]
        }
    }

    private static func testArguments(
        _ options: SwiftTestOptions,
        product: String?
    ) -> [String] {
        var arguments = ["test"]
        if let product { arguments += ["--test-product", product] }
        arguments += options.filters.flatMap { ["--filter", $0] }
        arguments += options.skips.flatMap { ["--skip", $0] }
        if options.parallel { arguments.append("--parallel") }
        if let workers = options.workers {
            arguments += ["--num-workers", String(workers)]
        }
        return arguments
    }

    var identityArguments: [String] { commandArguments }

    /// What a test operation adds to its process's environment.
    var processEnvironment: [String: String] {
        if case .test(let options, _) = self { options.processEnvironment } else { [:] }
    }

    var stageName: String {
        switch self {
        case .buildProduct(let product): "swift-package.build-product.\(product)"
        case .buildTarget(let target): "swift-package.compile.\(target)"
        case .test(_, let product):
            product.map { "swift-package.test.\($0)" } ?? "swift-package.test"
        case .productsPath: "swift-package.products-publication"
        }
    }
}

private struct SwiftPMAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let processes: [SwiftPMProcess]
        let productsDirectory: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(UInt64(processes.count))
            for process in processes {
                encoder.append(nested: HostSwiftPMCommandIdentity(command: process.command))
            }
            encoder.append(path: productsDirectory)
        }
    }

    static let kind = ActionKind(rawValue: "swift-package.invoke")

    let identity: Identity
    let requirements: ActionRequirements
    /// The environment the first process runs with, which planning resolves
    /// the declared `swift` tool through.
    let environment: [String: String]
    let productsDirectory: FilePath
    /// Where a test invocation records its run; nil for a build.
    let testResultsDirectory: FilePath?
    let scratchPath: FilePath
    let linkedLibraryDirectories: [FilePath]

    init(
        processes: [SwiftPMProcess],
        packageRoot: FilePath,
        scratchPath: FilePath,
        productsDirectory: FilePath,
        testResultsDirectory: FilePath?,
        linkedLibraryDirectories: [FilePath],
        platform: ExecutionPlatform,
        artifactTarget: ArtifactTarget?
    ) throws {
        guard let first = processes.first else {
            throw SwiftPMLoweringFailure.emptyInvocation
        }
        identity = Identity(processes: processes, productsDirectory: productsDirectory)
        environment = first.command.environment
        self.productsDirectory = productsDirectory
        self.testResultsDirectory = testResultsDirectory
        self.scratchPath = scratchPath
        self.linkedLibraryDirectories = linkedLibraryDirectories
        requirements = ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "swift", executable: first.command.executable, role: .semantic)
            ],
            effects: [
                ActionEffect(.read, scope: .input(packageRoot)),
                ActionEffect(.readWrite, scope: .scratch(scratchPath)),
            ] + linkedLibraryDirectories.map { ActionEffect(.read, scope: .input($0)) },
            lane: platform.operatingSystem == .macOS ? .hostExclusive : .linuxBuild,
            executionPlatform: platform,
            artifactTarget: artifactTarget)
    }

    func execute(in context: ActionContext) async throws {
        try LinkedLibraryScratch.discardOutputBuiltAgainstOtherLibraries(
            scratch: scratchPath, libraries: linkedLibraryDirectories, files: context.files)
        if let testResultsDirectory {
            try context.files.remove(testResultsDirectory)
            try context.files.createDirectory(testResultsDirectory)
        }
        for (index, process) in identity.processes.enumerated() {
            try context.cancellation.check()
            let start = ContinuousClock.now
            let result = try await context.commands.execute(process.command)
            context.observations.record(
                ActionStageObservation(
                    name: process.stageName,
                    durationNanoseconds: elapsedNanoseconds(since: start),
                    inputByteCount: 0,
                    outputByteCount: 0))
            guard result.succeeded else {
                throw result.executionFailure(reason: "Swift package command failed")
            }
            if let results = process.testResults,
                try context.files.metadata(for: results) != nil
            {
                context.observations.record(
                    testCases: try SwiftXUnitResults.decode(
                        context.files.read(results)))
            }
            if index == identity.processes.indices.last {
                try publishProductsDirectory(result.standardOutput, context: context)
            }
        }
        if let testResultsDirectory {
            // Written only once every test stage passed, so the record exists
            // exactly when the run it describes succeeded.
            let stages = identity.processes.filter { $0.testResults != nil }.map(\.stageName)
            try context.files.write(
                Array((stages.joined(separator: "\n") + "\n").utf8),
                to: testResultsDirectory.appending("passed"))
        }
    }

    private func publishProductsDirectory(
        _ output: String,
        context: ActionContext
    ) throws {
        let value = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = FilePath(value).lexicallyNormalized()
        guard !value.isEmpty, path.isAbsolute,
            path.isContained(in: scratchPath)
                || path == productsDirectory
        else {
            throw SwiftPMLoweringFailure.invalidBinPath(value)
        }
        if path == productsDirectory { return }
        // Relative, so the link names the same directory of this scratch
        // wherever the scratch sits: a build product carries it, and an
        // absolute target would name the producing machine's bin directory.
        let linkDirectory = productsDirectory.removingLastComponent()
        guard let binDirectory = path.relativeSubpath(from: scratchPath),
            let linkBelowScratch = linkDirectory.relativeSubpath(from: scratchPath)
        else {
            throw SwiftPMLoweringFailure.invalidBinPath(value)
        }
        let target =
            Array(repeating: "..", count: linkBelowScratch.components.count)
            + binDirectory.components.map(\.string)
        try context.files.createDirectory(linkDirectory)
        try context.files.replaceSymlink(
            at: productsDirectory,
            target: target.joined(separator: "/"))
    }
}

/// Keeps a SwiftPM scratch's build output consistent with the native libraries
/// it links. SwiftPM records neither a library found by `-L` search nor a header
/// reached through `-isystem`, so after the native build changes it would reuse
/// objects compiled against the previous build's headers and link them against
/// the new archives.
enum LinkedLibraryScratch {
    /// What a scratch holds besides build output: resolved dependencies, which
    /// a container build cannot fetch again, and the locks guarding them.
    static let dependencyState: Set<String> = [
        ".collider", ".collider.lock", ".lock", "CACHEDIR.TAG", "artifacts", "checkouts",
        "repositories", "workspace-state.json",
    ]
    static let stampName = ".collider-linked-libraries"

    /// Removes the scratch's build output when the libraries directly inside
    /// `libraries` differ in content from those it was last built against.
    /// Returns whether it did.
    @discardableResult
    static func discardOutputBuiltAgainstOtherLibraries(
        scratch: FilePath,
        libraries: [FilePath],
        files: ActionFileSystem
    ) throws -> Bool {
        guard !libraries.isEmpty else { return false }
        var encoder = IdentityEncoder()
        for directory in libraries {
            encoder.append(path: directory)
            guard try files.metadata(for: directory) != nil else { continue }
            let entries = try files.listDirectory(directory)
                .filter { try files.metadata(for: $0.path)?.type == .regular }
                .sorted { $0.relativePath < $1.relativePath }
            for library in entries {
                encoder.append(library.relativePath)
                encoder.append(try files.digest(file: library.path).description)
            }
        }
        let fingerprint = Array((ArtifactDigest.sha256(encoder.bytes).description + "\n").utf8)
        let stamp = scratch.appending(stampName)
        if try files.metadata(for: stamp) != nil, try files.read(stamp) == fingerprint {
            return false
        }
        try files.createDirectory(scratch)
        for entry in try files.listDirectory(scratch)
        where !dependencyState.contains(entry.relativePath) {
            try files.remove(entry.path)
        }
        try files.write(fingerprint, to: stamp)
        return true
    }
}

private struct HostSwiftPMCommandIdentity: ColliderActionIdentity {
    let command: CommandSpec

    func encode(into encoder: inout IdentityEncoder) {
        encoder.append(path: command.workingDirectory)
        encoder.appendSequence(
            IdentityEnvironment.recorded(command.environment)
        ) { environment, entry in
            environment.append(entry.key)
            environment.append(argument: entry.value)
        }
        encoder.appendSequence(command.arguments) { $0.append(argument: $1) }
    }
}

private struct SwiftPMDependencyMaterializationAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let command: CommandSpec
        let dependencyCache: FilePath
        let marker: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: HostSwiftPMCommandIdentity(command: command))
            encoder.append(path: dependencyCache)
            encoder.append(path: marker)
        }
    }

    static let kind = ActionKind(rawValue: "swift-package.materialize-dependencies")

    let identity: Identity
    let requirements: ActionRequirements
    let environment: [String: String]
    let command: CommandSpec
    let packageManifest: FilePath
    let lock: FilePath
    let marker: FilePath
    let checkouts: FilePath

    init(
        command: CommandSpec,
        packageRoot: FilePath,
        scratchPath: FilePath,
        dependencyCache: FilePath,
        lock: FilePath,
        marker: FilePath,
        platform: ExecutionPlatform
    ) throws {
        self.command = command
        packageManifest = packageRoot.appending("Package.swift")
        self.lock = lock
        self.marker = marker
        checkouts = scratchPath.appending("checkouts")
        identity = Identity(
            command: command,
            dependencyCache: dependencyCache,
            marker: marker)
        environment = command.environment
        requirements = ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "swift",
                    executable: command.executable,
                    role: .semantic)
            ],
            effects: [
                ActionEffect(.read, scope: .input(packageRoot)),
                ActionEffect(.readWrite, scope: .scratch(scratchPath)),
                ActionEffect(.readWrite, scope: .scratch(dependencyCache)),
            ],
            lane: .hostExclusive,
            networkAccess: .unrestricted,
            executionPlatform: platform)
    }

    func execute(in context: ActionContext) async throws {
        let result = try await context.commands.execute(command)
        guard result.succeeded else {
            throw result.executionFailure(reason: "Swift package command failed")
        }
        // A pinned dependency is identified by its revision, so when this
        // materialization happened to run is not part of it. Compilation
        // records source timestamps, and carrying the moment of a fetch into a
        // product makes the product unreproducible on any machine that fetched
        // at a different moment.
        try context.files.normalizeTimestamps(
            under: checkouts,
            toSecondsSinceEpoch: pinnedDependencyTimestamp)
        try context.files.createDirectory(marker.removingLastComponent())
        var encoder = IdentityEncoder()
        encoder.append(try context.files.digest(file: packageManifest).description)
        encoder.append(try context.files.digest(file: lock).description)
        let digest = ArtifactDigest.sha256(encoder.bytes)
        try context.files.write(Array("\(digest)\n".utf8), to: marker)
    }
}

public enum SwiftPMLoweringFailure: Error, CustomStringConvertible, Sendable {
    case incompatibleBuildContexts(product: String, detail: String)
    case incompatibleTestContexts
    case emptyInvocation
    case invalidDependencyMaterialization
    case invalidBinPath(String)

    public var description: String {
        switch self {
        case .incompatibleBuildContexts(let product, let detail):
            """
            Swift product requirements for \(product) in one lowering group \
            have incompatible contexts: \(detail)
            """
        case .incompatibleTestContexts:
            "Swift test requirements in one lowering group have incompatible contexts"
        case .emptyInvocation:
            "SwiftPM lowering produced an empty physical invocation"
        case .invalidDependencyMaterialization:
            "SwiftPM dependency materialization requires a dependency cache and a lockfile"
        case .invalidBinPath(let value):
            "SwiftPM returned an invalid binary output path: \(value)"
        }
    }
}

/// The one modification time every materialized dependency carries.
///
/// The value is arbitrary and its stability is the point: it has to be the
/// same on every machine and in every checkout, so it cannot be derived from
/// anything local. This is the first second of 2026 in UTC.
private let pinnedDependencyTimestamp: Int64 = 1_767_225_600
