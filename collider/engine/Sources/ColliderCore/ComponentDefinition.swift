import SystemPackage

public struct ComponentEntrypointID: RawRepresentable, Hashable, Codable, Sendable,
    CustomStringConvertible
{
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let build = Self(rawValue: "build")
    public static let bootstrap = Self(rawValue: "bootstrap")
    public static let generate = Self(rawValue: "generate")
    /// Compares a component's committed generated sources against regenerating
    /// them. Generation writes storage and a human adopts the result, so this
    /// is what a build runs: it reads both and writes neither.
    public static let verifyGeneratedSources = Self(rawValue: "verify.generated-sources")
    public static let testDefault = Self(rawValue: "test.default")
}

public struct ComponentDescriptor: Hashable, Sendable {
    public let id: ComponentID
    public let canonicalName: String
    public let directoryName: String
    public let aliases: Set<String>

    public init(
        id: ComponentID,
        canonicalName: String,
        directoryName: String,
        aliases: Set<String> = []
    ) {
        self.id = id
        self.canonicalName = canonicalName
        self.directoryName = directoryName
        self.aliases = aliases
    }
}

public struct ComponentEntrypoint: Hashable, Sendable {
    public let id: ComponentEntrypointID
    public let roots: Set<TaskID>

    public init(id: ComponentEntrypointID, roots: Set<TaskID>) {
        self.id = id
        self.roots = roots
    }
}

/// One generated source tree, in both of the places it exists.
///
/// Generation writes `generated` inside the build store; a human adopts it to
/// `committed` inside the checkout and commits the result. Declaring the pair
/// once is what keeps verification and adoption from disagreeing about which
/// file answers to which: verification proves the two are equal, and adoption
/// is the only supported way to make them so.
public struct GeneratedSourceMapping: Hashable, Sendable {
    public let generated: FilePath
    public let committed: FilePath

    public init(generated: FilePath, committed: FilePath) {
        self.generated = generated
        self.committed = committed
    }
}

public struct ComponentDefinition: Sendable {
    public let descriptor: ComponentDescriptor
    public let tasks: [TaskDeclaration]
    public let entrypoints: [ComponentEntrypointID: ComponentEntrypoint]
    public let storage: [StorageDeclaration]
    public let generatedSources: [GeneratedSourceMapping]
    public let persistentWorkspaces: [PersistentWorkspaceDeclaration]

    public init(
        descriptor: ComponentDescriptor,
        tasks: [TaskDeclaration],
        entrypoints: [ComponentEntrypoint],
        storage: [StorageDeclaration] = [],
        generatedSources: [GeneratedSourceMapping] = []
    ) throws {
        var tasksByID: [TaskID: TaskDeclaration] = [:]
        for task in tasks {
            guard task.component == descriptor.id else {
                throw ComponentDefinitionFailure.foreignTask(
                    component: descriptor.id,
                    task: task.id,
                    owner: task.component)
            }
            guard tasksByID.updateValue(task, forKey: task.id) == nil else {
                throw ComponentDefinitionFailure.duplicateTask(task.id)
            }
        }

        var entrypointsByID: [ComponentEntrypointID: ComponentEntrypoint] = [:]
        for entrypoint in entrypoints {
            guard !entrypoint.roots.isEmpty else {
                throw ComponentDefinitionFailure.emptyEntrypoint(entrypoint.id)
            }
            guard
                entrypointsByID.updateValue(entrypoint, forKey: entrypoint.id) == nil
            else {
                throw ComponentDefinitionFailure.duplicateEntrypoint(entrypoint.id)
            }
            for root in entrypoint.roots where tasksByID[root] == nil {
                throw ComponentDefinitionFailure.unknownEntrypointRoot(
                    entrypoint: entrypoint.id,
                    task: root)
            }
        }
        for declaration in storage where declaration.owner != descriptor.id {
            throw ComponentDefinitionFailure.foreignStorage(
                component: descriptor.id,
                storage: declaration.id,
                owner: declaration.owner)
        }

        var workspacesByIdentity: [PersistentWorkspaceIdentity: PersistentWorkspaceDeclaration] =
            [:]
        for declaration in tasks.flatMap(Self.persistentWorkspaces) {
            if let existing = workspacesByIdentity[declaration.identity],
                existing != declaration
            {
                throw ComponentDefinitionFailure.conflictingPersistentWorkspace(
                    declaration.identity)
            }
            // A source workspace is the one kind whose cost is worth a
            // decision, and without one a large tree accumulates copies
            // nobody chose.
            if declaration.identity.role == "source" {
                guard declaration.residency != nil else {
                    throw ComponentDefinitionFailure.undeclaredWorkspaceResidency(
                        declaration.identity)
                }
            } else if declaration.residency != nil {
                throw ComponentDefinitionFailure.misplacedWorkspaceResidency(
                    declaration.identity)
            }
            workspacesByIdentity[declaration.identity] = declaration
        }

        self.descriptor = descriptor
        self.tasks = tasks
        self.entrypoints = entrypointsByID
        self.storage = storage
        self.generatedSources = generatedSources
        persistentWorkspaces = workspacesByIdentity.values.sorted {
            $0.identity.schedulingKey < $1.identity.schedulingKey
        }
    }

    public func addingStorage(
        _ declarations: [StorageDeclaration]
    ) throws -> ComponentDefinition {
        try ComponentDefinition(
            descriptor: descriptor,
            tasks: tasks,
            entrypoints: Array(entrypoints.values),
            storage: storage + declarations,
            generatedSources: generatedSources)
    }

    private static func persistentWorkspaces(
        in task: TaskDeclaration
    ) -> [PersistentWorkspaceDeclaration] {
        var declarations =
            task.action?.requirements.persistentWorkspaceEffects.map(\.workspace) ?? []
        for invocation in task.swiftProducts.map(\.invocation)
            + task.swiftTests.map(\.invocation)
        {
            guard case .oci(let configuration) = invocation.context.execution else {
                continue
            }
            if let buildWorkspace = configuration.buildWorkspace {
                declarations.append(buildWorkspace)
            }
            if let compilerCacheWorkspace = configuration.compilerCacheWorkspace {
                declarations.append(compilerCacheWorkspace)
            }
        }
        return declarations
    }
}

public protocol ColliderComponent: Sendable {
    static var descriptor: ComponentDescriptor { get }

    static func makeComponent(
        in context: RecipeContext
    ) throws -> ComponentDefinition
}

public protocol RecipeConfiguration: Sendable {}

public struct RecipeBuildContextID: RawRepresentable, Hashable, Codable, Sendable,
    CustomStringConvertible
{
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let hostDebug = Self(rawValue: "host.debug")
    public static let hostRelease = Self(rawValue: "host.release")
    /// The macOS host build of the root package against the Metal render SDK
    /// the graph publishes. It is a separate context from `hostDebug` because
    /// its search paths name that SDK, which the other host builds never read.
    public static let macOSARM64 = Self(rawValue: "macos.arm64.debug")
    /// Builds the Linux tools that assemble and publish products inside the
    /// builder image, for recipes that run one of them.
    public static let linuxAssembler = Self(rawValue: "linux.assembler")

    /// A Linux build context.
    ///
    /// The configuration is not defaulted. It was, to `.debug`, and three lanes
    /// took that by omission while the release gates asked for `.release`, so
    /// one closure compiles twice into separate scratch directories -- 5,140
    /// targets and 6,872 targets of a heavily overlapping graph, for 60% of a
    /// verification sweep. Which configuration a lane builds is a decision, and
    /// naming it is how the graph stops accumulating contexts nobody chose.
    /// The rule that lanes name their configuration and share one context per
    /// closure is in `docs/collider-architecture.md`, Execution and Scheduling.
    public static func linux(
        _ architecture: PlatformArchitecture,
        configuration: SwiftBuildConfiguration,
        sanitizer: String? = nil
    ) -> Self {
        let suffix = sanitizer.map { ".sanitize.\($0)" } ?? ""
        return Self(
            rawValue:
                "linux.\(architecture.rawValue).\(configuration.rawValue)\(suffix)")
    }

    public static func androidARM64(apiLevel: UInt32) -> Self {
        Self(rawValue: "android.arm64.api-\(apiLevel)")
    }
}

public struct RecipeContext: Sendable {
    public let repositoryRoot: FilePath
    public let cacheRoot: FilePath
    public let buildRoot: FilePath
    public let artifactRoot: FilePath
    public let identityRoot: FilePath
    public let logRoot: FilePath
    public let environment: [String: String]
    /// The placement roots this workspace resolves through, so a recipe names
    /// container paths from the same declaration identity resolves through.
    public let identityPathMap: IdentityPathMap
    public let buildContexts: [RecipeBuildContextID: SwiftPMInvocation]
    private let configurations: [ComponentID: any RecipeConfiguration]

    public init(
        repositoryRoot: FilePath,
        cacheRoot: FilePath,
        buildRoot: FilePath? = nil,
        artifactRoot: FilePath? = nil,
        identityRoot: FilePath? = nil,
        logRoot: FilePath? = nil,
        environment: [String: String],
        identityPathMap: IdentityPathMap = .empty,
        buildContexts: [RecipeBuildContextID: SwiftPMInvocation] = [:],
        configurations: [ComponentID: any RecipeConfiguration] = [:]
    ) {
        self.repositoryRoot = repositoryRoot
        self.cacheRoot = cacheRoot
        self.buildRoot = buildRoot ?? cacheRoot.appending("build")
        self.artifactRoot = artifactRoot ?? cacheRoot.appending("artifacts")
        self.identityRoot = identityRoot ?? cacheRoot.appending("identity")
        self.logRoot = logRoot ?? cacheRoot.appending("logs")
        self.environment = environment
        self.identityPathMap = identityPathMap
        self.buildContexts = buildContexts
        self.configurations = configurations
    }

    public func componentRoot(_ descriptor: ComponentDescriptor) -> FilePath {
        repositoryRoot.appending(descriptor.directoryName)
    }

    /// Where a host path appears inside an execution environment.
    public func executionPath(_ path: FilePath) -> String {
        identityPathMap.executionPath(path)
    }

    public func swiftPM(
        _ id: RecipeBuildContextID
    ) throws -> SwiftPMInvocation {
        guard let invocation = buildContexts[id] else {
            throw RecipeContextFailure.missingBuildContext(id)
        }
        return invocation
    }

    public func configuration<Value: RecipeConfiguration>(
        _ type: Value.Type = Value.self,
        for component: ComponentID
    ) throws -> Value {
        guard let value = configurations[component] else {
            throw RecipeContextFailure.missingConfiguration(component)
        }
        guard let typed = value as? Value else {
            throw RecipeContextFailure.invalidConfigurationType(component)
        }
        return typed
    }

    public func configurationIfPresent<Value: RecipeConfiguration>(
        _ type: Value.Type = Value.self,
        for component: ComponentID
    ) throws -> Value? {
        guard let value = configurations[component] else { return nil }
        guard let typed = value as? Value else {
            throw RecipeContextFailure.invalidConfigurationType(component)
        }
        return typed
    }

}

public enum RecipeContextFailure: Error, CustomStringConvertible, Sendable {
    case missingBuildContext(RecipeBuildContextID)
    case missingConfiguration(ComponentID)
    case invalidConfigurationType(ComponentID)

    public var description: String {
        switch self {
        case .missingBuildContext(let id):
            "recipe build context '\(id)' is not declared"
        case .missingConfiguration(let component):
            "recipe configuration for component '\(component)' is not declared"
        case .invalidConfigurationType(let component):
            "recipe configuration for component '\(component)' has the wrong type"
        }
    }
}

public struct ComponentEntrypointReference: Hashable, Sendable {
    public let component: ComponentID
    public let entrypoint: ComponentEntrypointID

    public init(component: ComponentID, entrypoint: ComponentEntrypointID) {
        self.component = component
        self.entrypoint = entrypoint
    }
}

public struct ComponentSelectionGroup: Hashable, Sendable {
    public let name: String
    public let components: Set<ComponentID>

    public init(name: String, components: Set<ComponentID>) {
        self.name = name
        self.components = components
    }
}

public struct ComponentEntrypointRoute: Hashable, Sendable {
    public let spelling: String
    public let requestedEntrypoint: ComponentEntrypointID
    public let destinations: [ComponentEntrypointReference]

    public init(
        spelling: String,
        requestedEntrypoint: ComponentEntrypointID,
        destinations: [ComponentEntrypointReference]
    ) {
        self.spelling = spelling
        self.requestedEntrypoint = requestedEntrypoint
        self.destinations = destinations
    }
}

public struct ComponentEntrypointRequest: Hashable, Sendable {
    public let spelling: String
    public let entrypoint: ComponentEntrypointID

    public init(
        spelling: String,
        entrypoint: ComponentEntrypointID
    ) {
        self.spelling = spelling
        self.entrypoint = entrypoint
    }

    public init(
        entrypoint: ComponentEntrypointID,
        selection: String?
    ) {
        spelling = selection ?? "all"
        self.entrypoint = entrypoint
    }
}

public struct ComponentCatalog: Sendable {
    public let components: [ComponentDefinition]
    public let groups: [ComponentSelectionGroup]
    public let routes: [ComponentEntrypointRoute]
    public let publicEntrypoints: [ComponentEntrypointRequest]

    public init(
        components: [ComponentDefinition],
        groups: [ComponentSelectionGroup] = [],
        routes: [ComponentEntrypointRoute] = [],
        publicEntrypoints: [ComponentEntrypointRequest]
    ) {
        self.components = components
        self.groups = groups
        self.routes = routes
        self.publicEntrypoints = publicEntrypoints
    }

    public var tasks: [TaskDeclaration] {
        components.flatMap(\.tasks)
    }

    public var storage: [StorageDeclaration] {
        components.flatMap(\.storage)
    }

    public var imagePreparations: [OCIImagePreparation] {
        tasks.compactMap(\.action).flatMap(\.imagePreparations)
    }

    public func workflowLocks(
        for declaration: StorageDeclaration
    ) throws -> Set<TaskLock> {
        try StorageCatalog.workflowLocks(for: declaration, tasks: tasks)
    }
}

public enum ComponentDefinitionFailure: Error, CustomStringConvertible, Sendable {
    case foreignTask(component: ComponentID, task: TaskID, owner: ComponentID)
    case duplicateTask(TaskID)
    case duplicateEntrypoint(ComponentEntrypointID)
    case emptyEntrypoint(ComponentEntrypointID)
    case unknownEntrypointRoot(entrypoint: ComponentEntrypointID, task: TaskID)
    case foreignStorage(component: ComponentID, storage: String, owner: ComponentID)
    case conflictingPersistentWorkspace(PersistentWorkspaceIdentity)
    case undeclaredWorkspaceResidency(PersistentWorkspaceIdentity)
    case misplacedWorkspaceResidency(PersistentWorkspaceIdentity)

    public var description: String {
        switch self {
        case .foreignTask(let component, let task, let owner):
            "component '\(component)' contains task '\(task)' owned by '\(owner)'"
        case .duplicateTask(let task):
            "duplicate task '\(task)' in component definition"
        case .duplicateEntrypoint(let entrypoint):
            "duplicate component entrypoint '\(entrypoint)'"
        case .emptyEntrypoint(let entrypoint):
            "component entrypoint '\(entrypoint)' has no roots"
        case .unknownEntrypointRoot(let entrypoint, let task):
            "component entrypoint '\(entrypoint)' names unknown root task '\(task)'"
        case .foreignStorage(let component, let storage, let owner):
            "component '\(component)' contains storage '\(storage)' owned by '\(owner)'"
        case .undeclaredWorkspaceResidency(let identity):
            "persistent workspace '\(identity.key)' holds materialized source "
                + "and must declare whether it stays between builds"
        case .misplacedWorkspaceResidency(let identity):
            "persistent workspace '\(identity.key)' declares residency without "
                + "holding source; build and compiler-cache workspaces hold "
                + "intermediates that are reconstructed by definition"
        case .conflictingPersistentWorkspace(let identity):
            "component declares conflicting persistent workspace '\(identity.schedulingKey)'"
        }
    }
}
