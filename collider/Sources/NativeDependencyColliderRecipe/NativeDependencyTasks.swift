import ColliderCore
import Foundation
import SystemPackage

/// Where native dependencies live in a cache. The `native-deps` component
/// owns `native-deps/<key>/`: each packaged build under
/// `builds/<fingerprint>` and the tree consumers read under `tree`. The recipe
/// that builds a dependency owns where its build exports what packaging reads,
/// `native-builds/<key>/`.
package struct NativeDependencyLayout: Sendable {
    package let root: FilePath
    package let exportsRoot: FilePath

    package init(cacheRoot: FilePath) {
        root = cacheRoot.appending("native-deps")
        exportsRoot = cacheRoot.appending("native-builds")
    }

    /// The storage root the `native-deps` component declares for a dependency.
    package func storage(_ dependency: NativeDependency) -> FilePath {
        root.appending(dependency.key)
    }

    /// Where the recipe's build of a dependency exports its outputs.
    package func exports(_ dependency: NativeDependency) -> FilePath {
        exportsRoot.appending(dependency.key)
    }

    package func build(_ dependency: NativeDependency, fingerprint: ArtifactDigest) -> FilePath {
        storage(dependency).appending("builds/\(fingerprint.hexadecimal)")
    }

    package func tree(_ dependency: NativeDependency) -> FilePath {
        storage(dependency).appending("tree")
    }
}

/// The component that owns every prebuilt's consumer and packaging tasks.
/// Recipes contribute each dependency's definition and build; this component
/// turns them into the tasks consumers read through. `bootstrap native-deps`
/// installs every prebuilt: from the product store, or from the local build
/// for its fingerprint. `build native-deps` builds each from source and
/// packages it, and no other entrypoint reaches that producer side; a consumer
/// never depends on it, so the two run in that order.
package enum NativeDependencyComponent {
    package static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "native-deps"),
        canonicalName: "native-deps",
        directoryName: "collider/Sources/NativeDependencyColliderRecipe")

    /// One recipe's dependencies: their consumer and packaging tasks.
    package struct Contribution: Sendable {
        package var tasks: [TaskDeclaration] = []
        package var producerRoots: Set<TaskID> = []
        package var consumerRoots: Set<TaskID> = []
        package var storage: [StorageDeclaration] = []

        package init() {}

        /// Adds `dependency`, built by the tasks that produce `consuming`.
        package mutating func add(
            _ dependency: NativeDependency,
            fingerprint: ArtifactDigest,
            layout: NativeDependencyLayout,
            consuming artifacts: [ArtifactReference],
            entries: [PackageNativeDependencyAction.Entry]
        ) throws -> NativeDependencyArtifacts {
            let (package, build) = try NativeDependencyTasks.producer(
                dependency, fingerprint: fingerprint, layout: layout,
                consuming: artifacts, entries: entries)
            let consumer = try NativeDependencyTasks.consumer(
                dependency, fingerprint: fingerprint, layout: layout)
            tasks += [package, consumer.task]
            producerRoots.insert(package.id)
            consumerRoots.insert(consumer.task.id)
            storage.append(
                StorageDeclaration(
                    id: "native-deps-\(dependency.key)",
                    owner: descriptor.id,
                    producers: [.task(package.id), .task(consumer.task.id)],
                    storageClass: .cache,
                    root: layout.storage(dependency),
                    safetyRoot: layout.root,
                    retentionPolicy: .singleWorkingSet))
            return NativeDependencyArtifacts(tree: consumer.tree, build: build)
        }
    }

    package static func makeComponent(
        contributions: [Contribution]
    ) throws -> ComponentDefinition {
        try ComponentDefinition(
            descriptor: descriptor,
            tasks: contributions.flatMap(\.tasks),
            entrypoints: [
                ComponentEntrypoint(
                    id: .bootstrap,
                    roots: contributions.reduce(into: Set()) { $0.formUnion($1.consumerRoots) }),
                ComponentEntrypoint(
                    id: .build,
                    roots: contributions.reduce(into: Set()) { $0.formUnion($1.producerRoots) }),
            ],
            storage: contributions.flatMap(\.storage))
    }
}

/// What one prebuilt gives the rest of the graph.
package struct NativeDependencyArtifacts: Sendable {
    /// The installed tree every build, test, and SDK task reads.
    package let tree: ArtifactReference
    /// The packaged local build, in the tree's layout. Only another
    /// dependency's producer reads it: a producer reading a consumer's tree
    /// would need that prebuilt installed before `collider build native-deps`
    /// could build it.
    package let build: ArtifactReference
}

package enum NativeDependencyTasks {
    package static func consumerID(_ dependency: NativeDependency) -> TaskID {
        TaskID(rawValue: "native-deps.\(dependency.name).\(dependency.platform)")
    }

    package static func producerID(_ dependency: NativeDependency) -> TaskID {
        TaskID(rawValue: "native-deps.package.\(dependency.name).\(dependency.platform)")
    }

    /// The task every consumer reads a prebuilt through. Its identity is the
    /// fingerprint and nothing the host contributes, so protected main's
    /// product for it is fetched on every runner and machine whose declared
    /// inputs match. Executed instead, it installs the producer's local build.
    package static func consumer(
        _ dependency: NativeDependency,
        fingerprint: ArtifactDigest,
        layout: NativeDependencyLayout
    ) throws -> (task: TaskDeclaration, tree: ArtifactReference) {
        var builder = TaskBuilder(
            id: consumerID(dependency), component: NativeDependencyComponent.descriptor.id)
        let treePath = layout.tree(dependency)
        let tree: ArtifactReference = try builder.output(
            "tree", path: treePath, validation: .nonEmptyDirectory)
        let task = builder.build(
            inputs: [.string(name: "fingerprint", value: fingerprint.hexadecimal)],
            locks: [.checkout("native-deps-\(dependency.key)")],
            action: try AnyColliderAction(
                InstallNativeDependencyAction(
                    execution: dependency.builtOn,
                    key: dependency.key,
                    fingerprint: fingerprint.hexadecimal,
                    build: layout.build(dependency, fingerprint: fingerprint),
                    tree: treePath)))
        return (task, tree)
    }

    /// The producer's packaging task: assembles the prebuilt's tree from the
    /// build outputs and header roots it consumes.
    package static func producer(
        _ dependency: NativeDependency,
        fingerprint: ArtifactDigest,
        layout: NativeDependencyLayout,
        consuming artifacts: [ArtifactReference],
        entries: [PackageNativeDependencyAction.Entry]
    ) throws -> (task: TaskDeclaration, build: ArtifactReference) {
        var builder = TaskBuilder(
            id: producerID(dependency), component: NativeDependencyComponent.descriptor.id)
        for artifact in artifacts { builder.consume(artifact) }
        let build = layout.build(dependency, fingerprint: fingerprint)
        let output: ArtifactReference = try builder.output(
            "build", path: build, validation: .nonEmptyDirectory)
        let task = builder.build(
            inputs: [.string(name: "fingerprint", value: fingerprint.hexadecimal)],
            locks: [.checkout("native-deps-\(dependency.key)")],
            action: try AnyColliderAction(
                PackageNativeDependencyAction(
                    entries: entries, destination: build, execution: dependency.builtOn)))
        return (task, output)
    }
}

/// Installs a producer's local build as the tree consumers read. Runs only
/// when the product store has no product for the fingerprint.
package struct InstallNativeDependencyAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let key: String
        let fingerprint: String
        let build: FilePath
        let tree: FilePath

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(key)
            encoder.append(fingerprint)
            encoder.append(path: build)
            encoder.append(path: tree)
        }
    }

    package static let kind: ActionKind = "native-deps.install"
    let execution: ExecutionPlatform?

    let key: String
    let fingerprint: String
    let build: FilePath
    let tree: FilePath

    package var identity: Identity {
        Identity(key: key, fingerprint: fingerprint, build: build, tree: tree)
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.read, scope: .input(build)),
                ActionEffect(.readWrite, scope: .scratch(FilePath(tree.string + ".candidate"))),
                ActionEffect(.readWrite, scope: .output(tree)),
            ],
            executionPlatform: execution)
    }

    package func execute(in context: ActionContext) async throws {
        guard try context.files.metadata(for: build) != nil else {
            throw NativeDependencyFailure.notBuilt(key: key, fingerprint: fingerprint)
        }
        let candidate = FilePath(tree.string + ".candidate")
        if try context.files.metadataWithoutFollowingSymlinks(for: candidate) != nil {
            try context.files.remove(candidate)
        }
        try context.files.copyTree(from: build, to: candidate)
        if try context.files.metadataWithoutFollowingSymlinks(for: tree) != nil {
            try context.files.remove(tree)
        }
        try context.files.move(from: candidate, to: tree)
    }
}

/// Assembles a prebuilt's tree: whole directories for libraries and
/// executables, and only header files from the source trees consumers
/// compile against, at the paths their search paths name.
package struct PackageNativeDependencyAction: ColliderAction {
    package struct Entry: Hashable, Sendable {
        package enum Selection: Hashable, Sendable {
            /// Every file.
            case all
            /// Header files only, by extension.
            case headers
        }

        package let source: FilePath
        /// Relative to the tree's root.
        package let destination: String
        package let selection: Selection

        package init(source: FilePath, destination: String, selection: Selection) {
            self.source = source
            self.destination = destination
            self.selection = selection
        }
    }

    package struct Identity: ColliderActionIdentity {
        let entries: [Entry]
        let destination: FilePath

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.appendSequence(entries) { encoder, entry in
                encoder.append(path: entry.source)
                encoder.append(entry.destination)
                encoder.append(entry.selection == .all ? "all" : "headers")
            }
            encoder.append(path: destination)
        }
    }

    /// The extensions C and C++ code includes. Hermes includes `.def` tables
    /// and boost `.ipp` implementations, so both are headers here.
    package static let headerExtensions: Set<String> = [
        "h", "hh", "hpp", "hxx", "inc", "inl", "ipp", "def", "tcc",
    ]

    package static let kind: ActionKind = "native-deps.package"

    let entries: [Entry]
    let destination: FilePath
    let execution: ExecutionPlatform?

    package init(entries: [Entry], destination: FilePath, execution: ExecutionPlatform? = nil) {
        self.entries = entries
        self.destination = destination
        self.execution = execution
    }

    package var identity: Identity { Identity(entries: entries, destination: destination) }

    package var requirements: ActionRequirements {
        ActionRequirements(
            effects: entries.map { ActionEffect(.read, scope: .input($0.source)) } + [
                ActionEffect(
                    .readWrite, scope: .scratch(FilePath(destination.string + ".candidate"))),
                ActionEffect(.readWrite, scope: .output(destination)),
            ],
            executionPlatform: execution)
    }

    package func execute(in context: ActionContext) async throws {
        let candidate = FilePath(destination.string + ".candidate")
        if try context.files.metadataWithoutFollowingSymlinks(for: candidate) != nil {
            try context.files.remove(candidate)
        }
        try context.files.createDirectory(candidate)
        for entry in entries {
            let target = candidate.appending(entry.destination)
            switch entry.selection {
            case .all:
                try context.files.createDirectory(target.removingLastComponent())
                try context.files.copyTree(from: entry.source, to: target)
            case .headers:
                for file in try context.files.listRecursively(entry.source)
                where file.metadata.type == .regular
                    && Self.headerExtensions.contains(
                        FilePath(file.relativePath).extension ?? "")
                {
                    let copy = target.appending(file.relativePath)
                    try context.files.createDirectory(copy.removingLastComponent())
                    try context.files.copy(
                        from: entry.source.appending(file.relativePath), to: copy)
                }
            }
        }
        if try context.files.metadataWithoutFollowingSymlinks(for: destination) != nil {
            try context.files.remove(destination)
        }
        try context.files.move(from: candidate, to: destination)
    }
}
