import Foundation
import SystemPackage

public enum SwiftBuildConfiguration: String, Codable, Hashable, Sendable {
    case debug
    case release
}

public enum SwiftPMBuildSystem: String, Codable, Hashable, Sendable {
    case native
    case swiftbuild
}

public enum SwiftDebugInformationFormat: String, Codable, Hashable, Sendable {
    case dwarf
    case codeview
    case none
}

public enum SwiftBuildTarget: Hashable, Sendable {
    /// Uses SwiftPM's default host target. The identity names the resolved host
    /// platform without forcing a `--triple` argument.
    case host(identity: String)
    case swiftSDK(name: String, targetTriple: String)
}

/// How SwiftPM runs: on the host at real paths, on every role. The
/// environment the build adds to the task's, and the artifacts it consumes
/// beyond its compilation inputs, such as the recorded host environment its
/// identity names.
public struct SwiftPMExecution: Hashable, Sendable {
    /// The role the build runs on: the macOS host by default.
    public let platform: ExecutionPlatform
    public let artifactTarget: ArtifactTarget?
    public let environment: [String: String]
    public let inputArtifacts: [ArtifactReference]
    /// Where dependencies resolve, in a networked task of their own, when the
    /// build itself runs without a network. Nil when the build resolves them.
    public let dependencyCache: FilePath?

    public init(
        platform: ExecutionPlatform = .macOSARM64Native,
        artifactTarget: ArtifactTarget? = nil,
        environment: [String: String] = [:],
        inputArtifacts: [ArtifactReference] = [],
        dependencyCache: FilePath? = nil
    ) {
        self.platform = platform
        self.artifactTarget = artifactTarget
        self.environment = environment
        self.inputArtifacts = inputArtifacts
        self.dependencyCache = dependencyCache
    }
}

/// The complete SwiftPM invocation context. `identityBytes` contains only the
/// settings that determine whether compilation artifacts may be reused.
public struct SwiftBuildContext: Hashable, Sendable {
    /// Host compilation jobs, one per performance core.
    ///
    /// The builder is an M2 Ultra: sixteen performance cores and eight
    /// efficiency ones. Ten left six of the sixteen idle. Sixteen rather than
    /// twenty-four because the efficiency cores are several times slower at
    /// this work -- that difference is what confining these services to them
    /// cost, before they were given the standard class -- so scheduling onto
    /// them buys a fraction of a core and competes for memory bandwidth with
    /// the jobs that matter. A compiler process is memory-hungry, and this is
    /// the count at which they still fit.
    ///
    /// This reaches task identity, and that is why it is a constant rather
    /// than read from the machine the way container allocation is.
    /// `SwiftPMDriverRequest` carries the job count and is JSON encoded
    /// wholesale into `SwiftPMInvocationAction.Identity`, so a count derived
    /// from the host would give the same package build a different identity on
    /// every differently sized machine, and a CI builder and a developer would
    /// share nothing. Raising it therefore does rebuild: it is a deliberate
    /// cost, not a free tuning knob.
    ///
    /// Making it follow the allocation means first taking the job count out of
    /// what a Swift build *is*, as the Chromium product build does. Until then
    /// a host with a different processor count runs at the count below and its
    /// sandbox are sized separately.
    ///
    /// One count, because there is one machine and one build on it. A separate
    /// container count of twelve existed to match a resource class sized for
    /// two concurrent guests; with one guest there is nothing to halve, and a
    /// container faces the same sixteen performance cores the host does.
    /// Twenty-four is not the answer for the same reason it was not the
    /// answer here: the remaining eight are efficiency cores, several times
    /// slower at this work, and they compete for memory bandwidth with the
    /// jobs that matter. What a container makes of those cores is still
    /// unmeasured; this is the one count this machine has evidence for.
    public static let defaultMaximumParallelism: UInt32 = 16

    public let packageRoot: FilePath
    public let buildSystem: SwiftPMBuildSystem
    public let configuration: SwiftBuildConfiguration
    public let debugInformationFormat: SwiftDebugInformationFormat?
    public let target: SwiftBuildTarget
    public let toolchainIdentity: String
    public let sanitizer: String?
    public let traits: [String]
    public let swiftFlags: [String]
    public let cFlags: [String]
    public let cxxFlags: [String]
    public let linkerFlags: [String]
    public let toolsets: [FilePath]
    public let staticSwiftStandardLibrary: Bool
    /// Whether every module is compiled for `@testable` import. A test always
    /// is: SwiftPM builds a test with testability, which a debug build has by
    /// default and a release build does not. See ``testing``.
    public let testability: Bool
    public let maximumParallelism: UInt32
    public let execution: SwiftPMExecution
    /// Placement-only roots this context's identity resolves through.
    ///
    /// Absolute paths that merely say where the host keeps things must not
    /// reach an identity, or the same source at two locations compiles twice
    /// and shares nothing. The CI checkout and the authoritative checkout are
    /// exactly that pair, and so are one checkout before and after it moves.
    /// Empty means no canonicalization, which is correct only where no such
    /// root exists.
    public let identityPathMap: IdentityPathMap

    public init(
        packageRoot: FilePath,
        buildSystem: SwiftPMBuildSystem = .swiftbuild,
        configuration: SwiftBuildConfiguration,
        debugInformationFormat: SwiftDebugInformationFormat? = nil,
        target: SwiftBuildTarget,
        toolchainIdentity: String,
        sanitizer: String? = nil,
        traits: [String] = [],
        swiftFlags: [String] = [],
        cFlags: [String] = [],
        cxxFlags: [String] = [],
        linkerFlags: [String] = [],
        toolsets: [FilePath] = [],
        staticSwiftStandardLibrary: Bool = false,
        testability: Bool = false,
        maximumParallelism: UInt32 = SwiftBuildContext.defaultMaximumParallelism,
        execution: SwiftPMExecution = SwiftPMExecution(),
        identityPathMap: IdentityPathMap = .empty
    ) {
        precondition(packageRoot.isAbsolute && packageRoot.isLexicallyNormal)
        precondition(maximumParallelism > 0)
        self.packageRoot = packageRoot
        self.buildSystem = buildSystem
        self.configuration = configuration
        self.debugInformationFormat = debugInformationFormat
        self.target = target
        self.toolchainIdentity = toolchainIdentity
        self.sanitizer = sanitizer
        self.traits = Array(Set(traits)).sorted()
        self.swiftFlags = swiftFlags
        self.cFlags = cFlags
        self.cxxFlags = cxxFlags
        self.linkerFlags = linkerFlags
        self.toolsets = toolsets
        self.staticSwiftStandardLibrary = staticSwiftStandardLibrary
        self.testability = testability || configuration == .debug
        self.maximumParallelism = maximumParallelism
        self.execution = execution
        self.identityPathMap = identityPathMap
    }

    /// The context a test of this context compiles in.
    ///
    /// SwiftPM compiles every module of a test for `@testable` import. A debug
    /// build already does, so a debug context's tests and products share one
    /// compilation. A release build does not: its tests compile every module
    /// differently from its products, and sharing a scratch directory makes
    /// each alternation between them recompile the whole package. The release
    /// context's tests therefore have a context, and a scratch, of their own.
    public var testing: SwiftBuildContext {
        guard !testability else { return self }
        return SwiftBuildContext(
            packageRoot: packageRoot, buildSystem: buildSystem,
            configuration: configuration,
            debugInformationFormat: debugInformationFormat, target: target,
            toolchainIdentity: toolchainIdentity, sanitizer: sanitizer,
            traits: traits, swiftFlags: swiftFlags, cFlags: cFlags,
            cxxFlags: cxxFlags, linkerFlags: linkerFlags, toolsets: toolsets,
            staticSwiftStandardLibrary: staticSwiftStandardLibrary,
            testability: true, maximumParallelism: maximumParallelism,
            execution: execution, identityPathMap: identityPathMap)
    }

    /// Stable canonical bytes used both in task identity and to derive the
    /// package scratch directory.
    public var identityBytes: [UInt8] {
        identityBytes(identityPathMap: identityPathMap)
    }

    public func identityBytes(identityPathMap: IdentityPathMap) -> [UInt8] {
        var encoder = IdentityEncoder(identityPathMap: identityPathMap)
        encoder.append(path: packageRoot)
        encoder.append(buildSystem.rawValue)
        encoder.append(configuration.rawValue)
        encoder.appendOptional(debugInformationFormat) {
            $0.append($1.rawValue)
        }
        switch target {
        case .host(let identity):
            encoder.append("host")
            encoder.append(identity)
        case .swiftSDK(let name, let targetTriple):
            encoder.append("swift-sdk")
            encoder.append(name)
            encoder.append(targetTriple)
        }
        encoder.append(toolchainIdentity)
        encoder.appendOptional(sanitizer) { $0.append($1) }
        append(traits, into: &encoder)
        append(swiftFlags, into: &encoder)
        append(cFlags, into: &encoder)
        append(cxxFlags, into: &encoder)
        append(linkerFlags, into: &encoder)
        encoder.appendSequence(toolsets) { $0.append(path: $1) }
        encoder.append(staticSwiftStandardLibrary)
        encoder.append(execution.platform.operatingSystem.rawValue)
        encoder.append(execution.platform.architecture.rawValue)
        encoder.appendSequence(execution.environment.sorted { $0.key < $1.key }) {
            $0.append($1.key)
            $0.append(canonicalizingPathsIn: $1.value)
        }
        encoder.appendSequence(execution.inputArtifacts) { $0.append(path: $1.path) }
        // A debug context is always testable, so only a release context's
        // testability distinguishes it.
        if testability && configuration != .debug {
            encoder.append("testability")
        }
        return encoder.bytes
    }
}

/// The shared construction contract for SwiftPM-backed task declarations.
public struct SwiftPMInvocation: Hashable, Sendable {
    public let context: SwiftBuildContext
    public let scratchPath: FilePath
    /// The scratch of ``testing``: ``scratchPath`` when this context's tests
    /// compile as its products do, and a directory of its own otherwise.
    public let testingScratchPath: FilePath
    public let swiftExecutable: CommandSpec.Executable
    public let dependencyLock: FilePath?
    public let sourceGraph: SwiftPackageSourceGraph
    /// Host directories of the native libraries this invocation links through
    /// `-L`. SwiftPM records neither a library found by search nor a header
    /// reached through `-isystem`, so a change to these leaves its incremental
    /// state looking current while it compiles and links against the old
    /// native build. The scratch is discarded when their content changes.
    public let linkedLibraryDirectories: [FilePath]

    /// `testingScratchPath` is where ``testing`` builds when its context
    /// differs from this one; without one, a sibling of `scratchPath`.
    public init(
        context: SwiftBuildContext,
        scratchPath: FilePath,
        testingScratchPath: FilePath? = nil,
        swiftExecutable: CommandSpec.Executable = .named("swift"),
        dependencyLock: FilePath? = nil,
        sourceGraph: SwiftPackageSourceGraph? = nil,
        linkedLibraryDirectories: [FilePath] = []
    ) {
        self.context = context
        self.scratchPath = scratchPath
        self.testingScratchPath =
            context.testing == context
            ? scratchPath
            : testingScratchPath
                ?? scratchPath.removingLastComponent().appending(
                    "\(scratchPath.lastComponent?.string ?? "scratch")-testing")
        self.swiftExecutable = swiftExecutable
        self.dependencyLock = dependencyLock
        self.sourceGraph = sourceGraph ?? .packageWide(context.packageRoot)
        self.linkedLibraryDirectories = linkedLibraryDirectories
    }

    /// Typed artifacts required to execute this invocation. Logical SwiftPM
    /// requirements retain these producer edges so selection includes every
    /// prerequisite before the requirements are lowered into physical tasks.
    public var artifactReferences: [ArtifactReference] {
        var references: [ArtifactReference] = []
        if case .artifact(let compiler) = swiftExecutable {
            references.append(compiler)
        }
        references.append(contentsOf: context.execution.inputArtifacts)
        return references
    }

    public var identityInput: ArtifactInput {
        .swiftBuildContext(context)
    }

    /// The invocation a test of this one runs as: its ``SwiftBuildContext/testing``
    /// context in its ``testingScratchPath``. Identical to this invocation
    /// when its tests compile as its products do.
    public var testing: SwiftPMInvocation {
        guard context.testing != context else { return self }
        return SwiftPMInvocation(
            context: context.testing,
            scratchPath: testingScratchPath,
            swiftExecutable: swiftExecutable,
            dependencyLock: dependencyLock,
            sourceGraph: sourceGraph,
            linkedLibraryDirectories: linkedLibraryDirectories)
    }

    public var postcondition: PathPostcondition {
        PathPostcondition(
            path: productsDirectory,
            validation: .nonEmptyDirectory)
    }

    public var lock: TaskLock {
        .shared(scratchPath.appending(".collider.lock"))
    }

    /// Stable Collider-owned access to SwiftPM's public binary output path.
    /// The SwiftPM action replaces this link from `swift build --show-bin-path`
    /// after every successful invocation.
    public var productsDirectory: FilePath {
        scratchPath.appending(".collider/products")
    }

    public var testResultsDirectory: FilePath {
        scratchPath.appending(".collider/test-results")
    }

    public func executable(_ product: String) -> FilePath {
        productsDirectory.appending(product)
    }

    public func product(
        package: String,
        product: String,
        packageRoot: FilePath,
        environment: [String: String],
        compilationArtifacts: ArtifactReferenceSet = .init(),
        prebuildTargets: [String] = [],
        expectedOutputs: [PathPostcondition] = []
    ) -> SwiftProductRequirement {
        // Resolution configuration belongs to host materialization. The
        // resolved product closure, not every pin in the lock, is consumed.
        let inputs = sourceGraph.inputs(forProduct: product) + hostToolchainInputs
        return SwiftProductRequirement(
            package: package,
            product: product,
            packageRoot: context.packageRoot,
            invocation: self,
            inputs: inputs,
            environment: environment,
            compilationArtifacts: compilationArtifacts,
            prebuildTargets: prebuildTargets,
            expectedOutputs: expectedOutputs)
    }

    /// The compiler a host build runs, which nothing else names: a container
    /// build's compiler is its image, and a typed compiler artifact is
    /// identified by its producer.
    private var hostToolchainInputs: [ArtifactInput] {
        if case .artifact = swiftExecutable { return [] }
        return [.tool(swiftExecutable)]
    }

    public func testProduct(
        package: String,
        testProduct: String,
        packageRoot: FilePath,
        environment: [String: String],
        compilationArtifacts: ArtifactReferenceSet = .init(),
        options: SwiftTestOptions = .init(),
        expectedBuildOutputs: [PathPostcondition] = []
    ) -> SwiftTestRequirement {
        var inputs = sourceGraph.testInputs + hostToolchainInputs
        if context.execution.inputArtifacts.isEmpty {
            // A test exercises the system's frameworks, so an operating
            // system update is a reason to run it again. A context that names
            // a recorded host environment already carries that.
            inputs.append(
                .string(
                    name: "host-operating-system",
                    value: ProcessInfo.processInfo.operatingSystemVersionString))
        }
        return SwiftTestRequirement(
            package: package,
            testProduct: testProduct,
            packageRoot: context.packageRoot,
            invocation: testing,
            inputs: inputs,
            environment: environment,
            compilationArtifacts: compilationArtifacts,
            options: options,
            expectedBuildOutputs: expectedBuildOutputs)
    }

    public func command(
        arguments: [String],
        workingDirectory: FilePath,
        environment: [String: String],
        output: CommandSpec.Output = .inherited
    ) -> CommandSpec {
        return CommandSpec(
            executable: swiftExecutable,
            arguments: commandArguments(arguments),
            workingDirectory: workingDirectory,
            environment: environment,
            output: output)
    }

    /// One built product run natively, at real paths, in the environment
    /// this invocation builds with.
    public func executableCommand(
        _ executable: FilePath,
        arguments: [String],
        workingDirectory: FilePath,
        environment: [String: String],
        artifactTarget: ArtifactTarget,
        environmentRecord: FilePath,
        inputs: [FilePath] = [],
        outputs: [FilePath] = [],
        fileOutputs: Set<FilePath> = []
    ) -> LinuxCommand {
        LinuxCommand(
            artifactTarget: artifactTarget,
            environmentRecord: environmentRecord,
            executable: .taskOutput(executable),
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: context.execution.environment.merging(environment) { $1 },
            inputs: [productsDirectory] + inputs,
            outputs: outputs,
            fileOutputs: fileOutputs)
    }

    public func commandArguments(_ arguments: [String]) -> [String] {
        guard let subcommand = arguments.first else {
            return contextArguments
        }
        return [subcommand] + contextArguments + arguments.dropFirst()
    }

    private var contextArguments: [String] {
        var arguments = [
            "--build-system", context.buildSystem.rawValue,
            "--configuration", context.configuration.rawValue,
            "--jobs", String(context.maximumParallelism),
            "--scratch-path", scratchPath.string,
            "--package-path", context.packageRoot.string,
        ]
        if let debugInformationFormat = context.debugInformationFormat {
            arguments += ["-debug-info-format", debugInformationFormat.rawValue]
        }
        if case .swiftSDK(let name, let targetTriple) = context.target {
            arguments += ["--swift-sdk", name, "--triple", targetTriple]
        }
        for toolset in context.toolsets {
            arguments += ["--toolset", toolset.string]
        }
        if context.staticSwiftStandardLibrary {
            arguments.append("--static-swift-stdlib")
        }
        if dependencyLock != nil {
            arguments.append("--only-use-versions-from-resolved-file")
        }
        // A build that cannot reach the network uses the checkouts its
        // dependency materialization resolved and never resolves itself. It
        // names the cache that materialization filled: without it SwiftPM
        // checks each checkout against its default cache, refetches every
        // repository missing there, and concurrent builds race in it.
        if let dependencyCache = context.execution.dependencyCache {
            arguments += ["--cache-path", dependencyCache.string, "--disable-automatic-resolution"]
        }
        if let sanitizer = context.sanitizer {
            arguments += ["--sanitize", sanitizer]
        }
        if !context.traits.isEmpty {
            arguments += ["--traits", context.traits.joined(separator: ",")]
        }
        for flag in context.swiftFlags {
            arguments += ["-Xswiftc", flag]
        }
        for flag in context.cFlags {
            arguments += ["-Xcc", flag]
        }
        for flag in context.cxxFlags {
            arguments += ["-Xcxx", flag]
        }
        for flag in context.linkerFlags {
            arguments += ["-Xlinker", flag]
        }
        return arguments
    }
}

/// One product that a task needs from the canonical Swift package. Recipes
/// declare requirements; ColliderRuntime unions them into one SwiftPM request.
public struct SwiftProductRequirement: Hashable, Sendable {
    /// Inputs read by the compiler, independent of the action consuming this product.
    public let compilationArtifacts: ArtifactReferenceSet
    public var artifactReferences: [ArtifactReference] {
        invocation.artifactReferences + compilationArtifacts.references
    }
    public let package: String
    public let product: String
    public let packageRoot: FilePath
    public let invocation: SwiftPMInvocation
    public let inputs: [ArtifactInput]
    public let environment: [String: String]
    public let prebuildTargets: [String]
    public let expectedOutputs: [PathPostcondition]

    public init(
        package: String,
        product: String,
        packageRoot: FilePath,
        invocation: SwiftPMInvocation,
        inputs: [ArtifactInput],
        environment: [String: String],
        compilationArtifacts: ArtifactReferenceSet = .init(),
        prebuildTargets: [String] = [],
        expectedOutputs: [PathPostcondition] = []
    ) {
        precondition(
            packageRoot == invocation.context.packageRoot,
            "Swift product requirement uses a different package root")
        precondition(!package.isEmpty, "Swift package identity is empty")
        precondition(!product.isEmpty, "Swift product name is empty")
        self.package = package
        self.product = product
        self.packageRoot = packageRoot
        self.invocation = invocation
        self.inputs = inputs
        self.environment = environment
        self.compilationArtifacts = compilationArtifacts
        self.prebuildTargets = prebuildTargets
        self.expectedOutputs = expectedOutputs
    }

    public var qualifiedProduct: String {
        "\(package):\(product)"
    }
}

/// One independently attributed test product. Collider unions compilation for
/// these requirements, then runs each selected product without rebuilding it.
public struct SwiftTestRequirement: Hashable, Sendable {
    public let compilationArtifacts: ArtifactReferenceSet
    public var artifactReferences: [ArtifactReference] {
        invocation.artifactReferences + compilationArtifacts.references
    }
    public let package: String
    public let testProduct: String
    public let packageRoot: FilePath
    public let invocation: SwiftPMInvocation
    public let inputs: [ArtifactInput]
    public let environment: [String: String]
    public let options: SwiftTestOptions
    public let expectedBuildOutputs: [PathPostcondition]

    public init(
        package: String,
        testProduct: String,
        packageRoot: FilePath,
        invocation: SwiftPMInvocation,
        inputs: [ArtifactInput],
        environment: [String: String],
        compilationArtifacts: ArtifactReferenceSet = .init(),
        options: SwiftTestOptions = .init(),
        expectedBuildOutputs: [PathPostcondition] = []
    ) {
        precondition(
            packageRoot == invocation.context.packageRoot,
            "Swift test requirement uses a different package root")
        precondition(!package.isEmpty, "Swift package identity is empty")
        precondition(!testProduct.isEmpty, "Swift test product name is empty")
        self.package = package
        self.testProduct = testProduct
        self.packageRoot = packageRoot
        self.invocation = invocation
        self.inputs = inputs
        self.environment = environment
        self.compilationArtifacts = compilationArtifacts
        self.options = options
        self.expectedBuildOutputs = expectedBuildOutputs
    }

    public var qualifiedProduct: String {
        "\(package):\(testProduct)"
    }
}

/// Which test products one test run builds and runs.
public enum SwiftTestScope: Hashable, Sendable {
    /// Every test product of the package, in one `swift test`.
    case package
    /// Each requirement's own test product, one `swift test --test-product`
    /// apiece. A context whose platform cannot build the package's whole test
    /// closure names the products it can.
    case product
}

public struct SwiftTestOptions: Hashable, Sendable {
    public let filters: [String]
    public let skips: [String]
    public let parallel: Bool
    public let workers: Int?
    public let scope: SwiftTestScope

    public init(
        filters: [String] = [],
        skips: [String] = [],
        parallel: Bool = false,
        workers: Int? = nil,
        scope: SwiftTestScope = .package
    ) {
        precondition(workers == nil || workers! > 0)
        self.filters = filters
        self.skips = skips
        self.parallel = parallel
        self.workers = workers
        self.scope = scope
    }

    public func addingFilter(_ filter: String?) -> SwiftTestOptions {
        guard let filter else { return self }
        return SwiftTestOptions(
            filters: filters + [filter],
            skips: skips,
            parallel: parallel,
            workers: workers,
            scope: scope)
    }
}

private func append(
    _ values: [String],
    into encoder: inout IdentityEncoder
) {
    // Compiler flags, not opaque strings: each one may carry a path.
    encoder.appendSequence(values) { $0.append(argument: $1) }
}

private func append(
    _ workspace: PersistentWorkspaceDeclaration,
    into encoder: inout IdentityEncoder
) {
    encoder.append(workspace.identity.key)
    encoder.appendOptional(workspace.identity.artifactTarget) { target, value in
        target.appendEnum(value.operatingSystem)
        target.appendEnum(value.architecture)
        target.appendOptional(value.abi) { $0.append($1) }
        target.appendOptional(value.androidAPILevel) { $0.append(UInt64($1)) }
    }
    encoder.append(workspace.identity.role)
    encoder.append(workspace.capacityBytes)
}
