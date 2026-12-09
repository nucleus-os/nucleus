import SystemPackage

/// A task's declared outputs, published under its identity so that another
/// machine with the same identity imports them instead of executing the task.
///
/// A product is a function of its identity: two machines that plan one
/// identity produce interchangeable outputs, so whichever executed it first
/// serves every other. Outputs are named by the placement root they lie under
/// and their path below it, never by an absolute host path.
public struct TaskProductManifest: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        /// The placement root, such as `cache` or `build`.
        public let root: String
        public let relativePath: String
        public let validation: PathValidation
        /// The entry's name inside the product's archive.
        public let archivePath: String

        public init(
            root: String,
            relativePath: String,
            validation: PathValidation,
            archivePath: String
        ) {
            self.root = root
            self.relativePath = relativePath
            self.validation = validation
            self.archivePath = archivePath
        }
    }

    public let task: TaskID
    public let identity: ArtifactDigest
    public let entries: [Entry]

    public init(task: TaskID, identity: ArtifactDigest, entries: [Entry]) {
        self.task = task
        self.identity = identity
        self.entries = entries
    }
}

/// Where task products are fetched from and published to.
public protocol TaskProductStore: Sendable {
    /// Imports the product for `identity` into the task's declared outputs and
    /// returns true, or returns false when no trusted product exists. A product
    /// that exists but fails verification is not imported.
    func fetch(
        _ task: TaskDeclaration,
        identity: ArtifactDigest,
        placement: IdentityPathMap
    ) async throws -> Bool

    /// Publishes the task's outputs under `identity`. Only a store configured
    /// to publish does anything.
    func publish(
        _ task: TaskDeclaration,
        identity: ArtifactDigest,
        placement: IdentityPathMap
    ) async throws
}

extension TaskDeclaration {
    /// The paths a product of this task carries: its outputs and the
    /// postconditions that make it clean.
    public var productPaths: [(path: FilePath, validation: PathValidation)] {
        var seen: Set<FilePath> = []
        var result: [(FilePath, PathValidation)] = []
        for (path, validation) in outputs.map({ ($0.path, $0.validation) })
            + postconditions.map({ ($0.path, $0.validation) })
        where seen.insert(path).inserted {
            result.append((path, validation))
        }
        return result
    }

    /// Whether this task's outputs can be a product: a task that runs every
    /// time names state no identity captures, a task whose outputs lie
    /// outside every placement root writes somewhere another machine cannot
    /// reproduce, and an unstorable one's outputs only mark local state.
    public func isProductEligible(placement: IdentityPathMap) -> Bool {
        isStorable && assessmentPolicy != .always
            && !productPaths.isEmpty
            && productPaths.allSatisfy { placement.placement(of: $0.path) != nil }
    }
}
