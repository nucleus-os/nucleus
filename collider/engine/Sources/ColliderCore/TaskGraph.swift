import Foundation
import SystemPackage

public enum ArtifactInput: Hashable, Sendable {
    case value(name: String, bytes: [UInt8])
    case string(name: String, value: String)
    case environment(name: String, value: String?)
    case swiftBuildContext(SwiftBuildContext)
    case file(FilePath)
    case tree(FilePath)
    /// Identifies the effective Git-owned tree independently of commit and
    /// checkout placement. Ignored files are not source inputs.
    case sourceCheckout(FilePath)
    /// Identifies several target directories in one Git-owned package closure.
    /// The paths are assessed together so one package graph does not launch a
    /// separate Git process for every target.
    case sourceCheckoutClosure([FilePath])
    case tool(CommandSpec.Executable)
}

public enum PathValidation: String, Hashable, Codable, Sendable {
    case exists
    /// A symbolic link whose target is meaningful to whoever reads it rather
    /// than to whoever staged it. A staged SDK read inside a container names
    /// the container's paths, which do not resolve on the host that wrote
    /// them, so resolving here would reject a correct link.
    case symlink
    case symlinkTarget
    case regularFile
    case executableFile
    case nonEmptyDirectory
    case json
}

public struct OutputDeclaration: Hashable, Sendable {
    public typealias Validation = PathValidation
    public let path: FilePath
    public let validation: PathValidation

    public init(path: FilePath, validation: PathValidation) {
        self.path = path
        self.validation = validation
    }
}

/// A path whose validity is required for task cleanliness but which is shared
/// state rather than an output owned by that task.
public struct PathPostcondition: Hashable, Sendable {
    public let path: FilePath
    public let validation: PathValidation

    public init(path: FilePath, validation: PathValidation) {
        self.path = path
        self.validation = validation
    }
}

public struct DirectoryNamePattern: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let contentIdentity = Self(rawValue: #"^[0-9a-f]{24}$"#)
    public static let contentIdentityCandidate = Self(
        rawValue: #"^\.[0-9a-f]{24}\.(prepared|preparing)$"#)
    public static let artifactDigestDirectory = Self(rawValue: #"^sha256-[0-9a-f]{64}$"#)
    public static let artifactDigestCandidate = Self(
        rawValue: #"^\.sha256-[0-9a-f]{64}\.prepared$"#)
}

public struct DirectoryRetentionRule: Hashable, Sendable {

    public let root: FilePath
    public let current: FilePath?
    public let retain: UInt32
    public let naming: DirectoryNamePattern

    public init(
        root: FilePath,
        current: FilePath? = nil,
        retain: UInt32,
        naming: DirectoryNamePattern
    ) {
        self.root = root
        self.current = current
        self.retain = retain
        self.naming = naming
    }
}

public struct DirectoryRetentionPlan: Hashable, Sendable {
    public let safetyRoot: FilePath
    public let rules: [DirectoryRetentionRule]

    public init(
        safetyRoot: FilePath,
        rules: [DirectoryRetentionRule]
    ) {
        self.safetyRoot = safetyRoot
        self.rules = rules
    }
}

public struct PersistentWorkspaceIdentity: Codable, Hashable, Sendable {
    public let key: String
    /// The target whose state this workspace holds, or nil when it holds none.
    ///
    /// Source a build reads and host tooling it produces belong to no single
    /// artifact target, and one checkout serving several products is the point
    /// of materializing it once.
    public let artifactTarget: ArtifactTarget?
    public let role: String

    public init(
        key: String,
        artifactTarget: ArtifactTarget?,
        role: String
    ) {
        self.key = key
        self.artifactTarget = artifactTarget
        self.role = role
    }

    package var schedulingKey: String {
        let fields = [
            key,
            artifactTarget?.operatingSystem.rawValue ?? "",
            artifactTarget?.architecture.rawValue ?? "",
            artifactTarget?.abi ?? "",
            artifactTarget?.androidAPILevel.map(String.init) ?? "",
            role,
        ]
        return fields.map { "\($0.utf8.count):\($0)" }.joined(separator: ":")
    }

    /// The name of this workspace's directory in the store: one directory per
    /// identity, so two actions that name one workspace share it.
    public var directoryName: String {
        let digest = ArtifactDigest.sha256(Array(schedulingKey.utf8))
        return "\(key)-\(digest.description.suffix(16))"
    }
}

public struct PersistentWorkspaceDeclaration: Codable, Hashable, Sendable {
    public let identity: PersistentWorkspaceIdentity
    public let capacityBytes: UInt64
    public let retentionPolicy: StorageRetentionPolicy
    /// Required of a workspace holding materialized source, meaningless
    /// elsewhere. A build or compiler-cache workspace holds intermediates that
    /// are reconstructed by definition; a source workspace holds a tree whose
    /// cost is worth a decision.
    public let residency: StorageResidency?

    public init(
        identity: PersistentWorkspaceIdentity,
        capacityBytes: UInt64,
        retentionPolicy: StorageRetentionPolicy = .explicitClean,
        residency: StorageResidency? = nil
    ) {
        self.identity = identity
        self.capacityBytes = capacityBytes
        self.retentionPolicy = retentionPolicy
        self.residency = residency
    }

    /// The allocation past which this workspace is treated as out of room.
    ///
    /// One policy rather than a number on each of forty-eight declarations,
    /// because the question every one of them answers is the same: is there
    /// enough left for the operation about to mount it. A workspace is a
    /// filesystem inside an image that cannot grow, so the alternative to
    /// stopping here is ENOSPC from inside a container, where the message
    /// describes a write -- `mkdtemp` failing, or a linker taking SIGBUS on an
    /// mmap'd output -- rather than a store that is full.
    ///
    /// Four fifths, because what remains has to hold one more operation rather
    /// than one more file. The sweep that filled this host's arm64 SwiftPM
    /// workspace was writing roughly twelve gigabytes per SwiftPM context
    /// against a hundred, so a ceiling reached at ninety-five percent would
    /// have been reported for the first time by the failure it exists to
    /// replace.
    public var exhaustionThresholdBytes: UInt64 {
        capacityBytes - capacityBytes / 5
    }
}

public enum TaskLock: Hashable, Sendable {
    case checkout(String)
    case shared(FilePath)
}

public enum TaskAssessmentPolicy: String, Hashable, Codable, Sendable {
    case always
    case incremental
}

public struct TaskDeclaration: Hashable, Sendable {
    public let id: TaskID
    public let component: ComponentID
    public let dependencies: [TaskID]

    /// Untyped dependency edges conservatively consume the dependency's final
    /// identity. Typed references consume only the named output content.
    package var identityDependencies: [TaskID] {
        let producers = Set(artifactReferences.map(\.producer))
        return dependencies.filter { !producers.contains($0) }
    }
    public let orderingDependencies: [TaskOrderingReference]
    public let artifactReferences: [ArtifactReference]
    public let outputSlots: [TaskOutputSlot]
    public let swiftProducts: [SwiftProductRequirement]
    public let swiftTests: [SwiftTestRequirement]
    public let inputs: [ArtifactInput]
    public let outputs: [OutputDeclaration]
    public let postconditions: [PathPostcondition]
    public let locks: [TaskLock]
    public let assessmentPolicy: TaskAssessmentPolicy
    public let recordsActiveArtifact: Bool
    /// Whether the product store may hold this task's outputs. A task whose
    /// effect lies in local state its outputs only mark -- a dependency
    /// resolution whose checkouts live in a scratch -- is never a product: a
    /// fetched marker would claim state the machine does not have.
    public let isStorable: Bool
    public let durationEstimationMode: String?
    public let action: AnyColliderAction?

    public init(
        id: TaskID,
        component: ComponentID,
        dependencies: [TaskID] = [],
        orderingDependencies: [TaskOrderingReference] = [],
        artifactReferences: [ArtifactReference] = [],
        outputSlots: [TaskOutputSlot] = [],
        swiftProducts: [SwiftProductRequirement] = [],
        swiftTests: [SwiftTestRequirement] = [],
        inputs: [ArtifactInput] = [],
        outputs: [OutputDeclaration] = [],
        postconditions: [PathPostcondition] = [],
        locks: [TaskLock] = [],
        assessmentPolicy: TaskAssessmentPolicy = .incremental,
        recordsActiveArtifact: Bool = false,
        isStorable: Bool = true,
        durationEstimationMode: String? = nil,
        action: AnyColliderAction? = nil
    ) {
        let swiftArtifactReferences =
            swiftProducts.flatMap(\.artifactReferences)
            + swiftTests.flatMap(\.artifactReferences)
        let allArtifactReferences = Self.uniqued(
            artifactReferences + swiftArtifactReferences)
        self.id = id
        self.component = component
        self.dependencies = Self.uniqued(
            dependencies + allArtifactReferences.map(\.producer))
        self.orderingDependencies = Self.uniqued(orderingDependencies)
        self.artifactReferences = allArtifactReferences
        self.outputSlots = outputSlots
        self.swiftProducts = swiftProducts
        self.swiftTests = swiftTests
        self.inputs = inputs
        self.outputs = outputs
        self.postconditions = postconditions
        self.locks = locks
        self.assessmentPolicy = assessmentPolicy
        self.recordsActiveArtifact = recordsActiveArtifact
        self.isStorable = isStorable
        self.durationEstimationMode = durationEstimationMode
        self.action = action
    }

    public var executionDependencies: [TaskID] {
        Self.uniqued(dependencies + orderingDependencies.map(\.producer))
    }

    private static func uniqued<Value: Hashable>(_ values: [Value]) -> [Value] {
        var seen: Set<Value> = []
        return values.filter { seen.insert($0).inserted }
    }

    public func addingDependencies(
        _ additionalDependencies: [TaskID]
    ) -> TaskDeclaration {
        TaskDeclaration(
            id: id,
            component: component,
            dependencies: dependencies
                + additionalDependencies.filter {
                    !dependencies.contains($0)
                },
            orderingDependencies: orderingDependencies,
            artifactReferences: artifactReferences,
            outputSlots: outputSlots,
            swiftProducts: swiftProducts,
            swiftTests: swiftTests,
            inputs: inputs,
            outputs: outputs,
            postconditions: postconditions,
            locks: locks,
            assessmentPolicy: assessmentPolicy,
            recordsActiveArtifact: recordsActiveArtifact,
            isStorable: isStorable,
            durationEstimationMode: durationEstimationMode,
            action: action)
    }

    /// The task as a role that fetches its product sees it: the same outputs,
    /// consuming nothing, since that role never executes it.
    public func fetchedFromOtherRole() -> TaskDeclaration {
        TaskDeclaration(
            id: id,
            component: component,
            outputSlots: outputSlots,
            outputs: outputs,
            postconditions: postconditions,
            assessmentPolicy: assessmentPolicy,
            recordsActiveArtifact: recordsActiveArtifact,
            isStorable: isStorable,
            durationEstimationMode: durationEstimationMode,
            action: action)
    }

    public func addingLocks(_ additionalLocks: [TaskLock]) -> TaskDeclaration {
        TaskDeclaration(
            id: id,
            component: component,
            dependencies: dependencies,
            orderingDependencies: orderingDependencies,
            artifactReferences: artifactReferences,
            outputSlots: outputSlots,
            swiftProducts: swiftProducts,
            swiftTests: swiftTests,
            inputs: inputs,
            outputs: outputs,
            postconditions: postconditions,
            locks: locks + additionalLocks.filter { !locks.contains($0) },
            assessmentPolicy: assessmentPolicy,
            recordsActiveArtifact: recordsActiveArtifact,
            isStorable: isStorable,
            durationEstimationMode: durationEstimationMode,
            action: action)
    }
}

public enum TaskGraphFailure: Error, CustomStringConvertible, Sendable {
    case duplicate(TaskID)
    case missing(task: TaskID, dependency: TaskID)
    case unknownArtifactReference(
        task: TaskID, producer: TaskID, slot: OutputSlotID)
    case cycle([TaskID])

    public var description: String {
        switch self {
        case .duplicate(let id): "duplicate task identifier '\(id)'"
        case .missing(let task, let dependency):
            "task '\(task)' has missing dependency '\(dependency)'"
        case .unknownArtifactReference(let task, let producer, let slot):
            "task '\(task)' references unknown artifact slot '\(producer).\(slot)'"
        case .cycle(let path):
            "task dependency cycle: " + path.map(\.rawValue).joined(separator: " -> ")
        }
    }
}

public struct TaskGraph: Sendable {
    private let tasks: [TaskID: TaskDeclaration]

    package var declarations: [TaskDeclaration] {
        tasks.values.sorted { $0.id.rawValue < $1.id.rawValue }
    }

    public init(_ declarations: [TaskDeclaration]) throws {
        var tasks: [TaskID: TaskDeclaration] = [:]
        for declaration in declarations {
            guard tasks.updateValue(declaration, forKey: declaration.id) == nil else {
                throw TaskGraphFailure.duplicate(declaration.id)
            }
        }
        for declaration in declarations {
            for dependency in declaration.executionDependencies
            where tasks[dependency] == nil {
                throw TaskGraphFailure.missing(task: declaration.id, dependency: dependency)
            }
            for reference in declaration.artifactReferences {
                guard
                    let producer = tasks[reference.producer],
                    producer.outputSlots.contains(where: {
                        $0.id == reference.slot && $0.path == reference.path
                    })
                else {
                    throw TaskGraphFailure.unknownArtifactReference(
                        task: declaration.id,
                        producer: reference.producer,
                        slot: reference.slot)
                }
            }
        }
        self.tasks = tasks
        _ = try orderedTasks(selecting: Array(tasks.keys))
    }

    public func orderedTasks(selecting selected: [TaskID]) throws -> [TaskDeclaration] {
        var permanent: Set<TaskID> = []
        var temporary: [TaskID] = []
        var result: [TaskDeclaration] = []

        func visit(_ id: TaskID) throws {
            if permanent.contains(id) { return }
            if let index = temporary.firstIndex(of: id) {
                throw TaskGraphFailure.cycle(Array(temporary[index...]) + [id])
            }
            guard let task = tasks[id] else {
                throw TaskGraphFailure.missing(task: id, dependency: id)
            }
            temporary.append(id)
            for dependency in task.executionDependencies { try visit(dependency) }
            temporary.removeLast()
            permanent.insert(id)
            result.append(task)
        }

        for id in selected { try visit(id) }
        return result
    }
}
