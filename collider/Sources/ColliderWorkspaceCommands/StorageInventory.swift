import ColliderCore
import ColliderPersistence
import Foundation
import SystemPackage

/// The filesystem object an entry names, as the kernel identifies it.
///
/// The collector compares it, with the modification time, against what the
/// inventory saw, so a path replaced between planning and removal is refused
/// rather than collected under a decision made about something else.
struct StorageFileID: Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
}

/// One directory entry the inventory found, by its real path.
struct StorageEntry: Hashable, Sendable {
    let path: FilePath
    let modified: Date?
    let fileID: StorageFileID?

    var name: String { path.lastComponent?.string ?? "" }

    /// Reads `path` without following a final symbolic link; nil if absent.
    static func observe(_ path: FilePath) -> StorageEntry? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path.string)
        else { return nil }
        let fileID: StorageFileID? =
            if let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
                let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
            {
                StorageFileID(device: device, inode: inode)
            } else {
                nil
            }
        return StorageEntry(
            path: path,
            modified: attributes[.modificationDate] as? Date,
            fileID: fileID)
    }
}

/// A context matching a declaration's naming at a depth it does not declare.
struct MisplacedStorageContext: Hashable, Sendable {
    let path: FilePath
    let depth: UInt32
}

/// What one declared root holds that its retention policy decides about.
struct DeclaredStorageInventory: Sendable {
    let declaration: StorageDeclaration
    /// The root with symbolic links resolved; every entry is beneath it.
    let resolvedRoot: FilePath
    let exists: Bool
    /// Generations, history entries, or identity contexts, by policy.
    let entries: [StorageEntry]
    let interruptedCandidates: [StorageEntry]
    let activeGenerationName: String?
    /// Set only when no context sits at the declared depth but one sits at
    /// another: a declaration that cannot see its own contexts.
    let misplacedContext: MisplacedStorageContext?
}

/// Everything Collider's store holds that retention decides about, read once
/// and decided on by ``StorageRetentionPlanner`` without touching the disk.
struct StorageInventory: Sendable {
    let declared: [DeclaredStorageInventory]
    let workspaceRoot: FilePath
    let workspaces: [StorageEntry]
    let declaredWorkspaces: [String: PersistentWorkspaceDeclaration]
    /// Resolved scratch paths of every SwiftPM invocation the catalog plans.
    let reachableContexts: Set<FilePath>
    let runRoot: FilePath
    /// Runs the run registry's history windows no longer keep.
    let expiredRuns: [RecordedRun]

    static func take(
        context: WorkspaceContext,
        catalog: ComponentCatalog
    ) async throws -> StorageInventory {
        let runRoot = context.logRoot.appending("runs")
        let retainedRuns = catalog.storage.lazy.compactMap { declaration -> Int? in
            guard declaration.storageClass == .runRecord,
                case .boundedHistory(let maximumEntries) = declaration.retentionPolicy
            else { return nil }
            return Int(maximumEntries)
        }.first
        let expiredRuns =
            if let retainedRuns {
                await RunRegistry(root: runRoot).reclaimableRuns(keeping: retainedRuns)
            } else {
                [RecordedRun]()
            }
        var declaredWorkspaces: [String: PersistentWorkspaceDeclaration] = [:]
        for workspace in catalog.components.flatMap(\.persistentWorkspaces) {
            if let existing = declaredWorkspaces[workspace.identity.directoryName],
                existing != workspace
            {
                throw WorkspaceFailure.message(
                    "persistent workspace '\(workspace.identity.directoryName)' has "
                        + "conflicting declarations")
            }
            declaredWorkspaces[workspace.identity.directoryName] = workspace
        }
        let workspaceRoot = context.cacheRoot.appending("workspaces")
        return StorageInventory(
            declared: try catalog.storage.sorted { $0.id < $1.id }.map(inventory(of:)),
            workspaceRoot: workspaceRoot,
            workspaces: try directories(in: workspaceRoot).compactMap(StorageEntry.observe),
            declaredWorkspaces: declaredWorkspaces,
            reachableContexts: Set(
                catalog.tasks.flatMap { task in
                    (task.swiftProducts.map(\.invocation) + task.swiftTests.map(\.invocation))
                        .map { resolved($0.scratchPath) }
                }),
            runRoot: runRoot,
            expiredRuns: expiredRuns)
    }

    private static func inventory(
        of declaration: StorageDeclaration
    ) throws -> DeclaredStorageInventory {
        let root = resolved(declaration.root)
        let exists = FileManager.default.fileExists(atPath: root.string)
        var entries: [FilePath] = []
        var interrupted: [FilePath] = []
        var activeName: String?
        var misplaced: MisplacedStorageContext?
        if exists {
            switch declaration.retentionPolicy {
            case .taskIdentityContexts(let location, _):
                var enclosing = [root]
                for _ in 0..<location.intermediateLevels {
                    enclosing = try enclosing.flatMap(directories(in:))
                }
                entries = try enclosing.flatMap {
                    try matching(directories(in: $0), location.naming)
                }
                if entries.isEmpty {
                    misplaced = try misplacedContext(under: root, location: location)
                }
            case .boundedHistory where declaration.storageClass != .runRecord:
                entries = try FileManager.default.contentsOfDirectory(atPath: root.string)
                    .map { root.appending($0) }
                    .filter { !isSymbolicLink($0) }
            case .keepActiveAndRollback:
                let all = try directories(in: root)
                if let naming = declaration.generationNaming {
                    entries = try matching(all, naming)
                }
                if let naming = declaration.interruptedCandidateNaming {
                    interrupted = try matching(all, naming)
                }
                activeName = declaration.activeGenerationLink.flatMap(activeGeneration(link:))
            default:
                break
            }
        }
        return DeclaredStorageInventory(
            declaration: declaration,
            resolvedRoot: root,
            exists: exists,
            entries: entries.compactMap(StorageEntry.observe),
            interruptedCandidates: interrupted.compactMap(StorageEntry.observe),
            activeGenerationName: activeName,
            misplacedContext: misplaced)
    }

    private static func misplacedContext(
        under root: FilePath,
        location: ContextLocation
    ) throws -> MisplacedStorageContext? {
        var frontier = [root]
        var depth: UInt32 = 0
        while !frontier.isEmpty, depth <= location.intermediateLevels + 2 {
            if depth != location.intermediateLevels,
                let found = try frontier.lazy.flatMap({
                    try matching(directories(in: $0), location.naming)
                }).first
            {
                return MisplacedStorageContext(path: found, depth: depth)
            }
            frontier = try frontier.flatMap(directories(in:))
            depth += 1
        }
        return nil
    }

    private static func activeGeneration(link: FilePath) -> String? {
        guard isSymbolicLink(link),
            let destination = try? FileManager.default.destinationOfSymbolicLink(
                atPath: link.string)
        else { return nil }
        return URL(
            fileURLWithPath: destination,
            relativeTo: URL(fileURLWithPath: link.removingLastComponent().string)
        )
        .standardizedFileURL.lastPathComponent
    }
}

/// Real directories directly in `root`, never following a symbolic link.
func directories(in root: FilePath) throws -> [FilePath] {
    guard FileManager.default.fileExists(atPath: root.string) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: root.string).sorted()
        .map { root.appending($0) }
        .filter { path in
            (try? FileManager.default.attributesOfItem(atPath: path.string)[.type]
                as? FileAttributeType) == .typeDirectory
        }
}

func isSymbolicLink(_ path: FilePath) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: path.string)[.type] as? FileAttributeType)
        == .typeSymbolicLink
}

func resolved(_ path: FilePath) -> FilePath {
    FilePath(URL(fileURLWithPath: path.string).resolvingSymlinksInPath().path)
        .lexicallyNormalized()
}

private func matching(_ paths: [FilePath], _ pattern: DirectoryNamePattern) throws -> [FilePath] {
    let expression = try NSRegularExpression(pattern: pattern.rawValue)
    return paths.filter { path in
        let name = path.lastComponent?.string ?? ""
        return expression.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }
}
