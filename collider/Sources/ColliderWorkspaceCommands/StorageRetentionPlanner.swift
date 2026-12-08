import ColliderCore
import ColliderPersistence
import Foundation
import SystemPackage

/// One object the store holds that retention decides about.
struct StorageObject: Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case generation
        case interruptedCandidate
        case historyEntry
        case identityContext
        case workspace
        case runRecord
    }

    let kind: Kind
    /// The storage declaration, workspace directory name, or run that owns it.
    let owner: String
    let entry: StorageEntry
    /// The directory the object must stay strictly beneath to be removed.
    let containmentRoot: FilePath
}

struct StorageDecision: Hashable, Sendable {
    let object: StorageObject
    let reclaimable: Bool
    let reason: String
}

/// When a collection happens, which decides how much it may take.
enum StorageCollectionScope: Sendable {
    /// After a successful graph command: identity contexts beyond each
    /// declaration's retained count, history, generations, and expired runs.
    /// Undeclared workspaces stay, because another catalog may declare them.
    case afterSuccessfulRun
    /// An operator's `cache prune`: everything unreachable, including every
    /// unreachable identity context and every undeclared workspace.
    case explicitPrune
}

/// Decides, without touching the disk, what an inventory retains and what it
/// may reclaim, and why.
enum StorageRetentionPlanner {
    static func plan(
        _ inventory: StorageInventory,
        scope: StorageCollectionScope
    ) throws -> [StorageDecision] {
        var decisions: [StorageDecision] = []
        for storage in inventory.declared {
            decisions += try plan(storage, reachable: inventory.reachableContexts, scope: scope)
        }
        for workspace in inventory.workspaces {
            let object = StorageObject(
                kind: .workspace, owner: workspace.name, entry: workspace,
                containmentRoot: inventory.workspaceRoot)
            if inventory.declaredWorkspaces[workspace.name] != nil {
                decisions.append(.init(object: object, reclaimable: false, reason: "declared"))
            } else {
                decisions.append(
                    .init(
                        object: object, reclaimable: scope == .explicitPrune,
                        reason: scope == .explicitPrune
                            ? "no declaration claims it"
                            : "undeclared here; only an explicit prune collects it"))
            }
        }
        for run in inventory.expiredRuns {
            decisions.append(
                .init(
                    object: StorageObject(
                        kind: .runRecord, owner: run.id.rawValue,
                        entry: StorageEntry(path: run.directory, modified: nil, fileID: nil),
                        containmentRoot: inventory.runRoot),
                    reclaimable: true,
                    reason: "beyond the retained run history"))
        }
        return decisions
    }

    private static func plan(
        _ storage: DeclaredStorageInventory,
        reachable: Set<FilePath>,
        scope: StorageCollectionScope
    ) throws -> [StorageDecision] {
        let declaration = storage.declaration
        func object(_ kind: StorageObject.Kind, _ entry: StorageEntry) -> StorageObject {
            StorageObject(
                kind: kind, owner: declaration.id, entry: entry,
                containmentRoot: storage.resolvedRoot)
        }
        switch declaration.retentionPolicy {
        case .taskIdentityContexts(let location, let retaining):
            if let misplaced = storage.misplacedContext {
                throw StorageCatalogFailure.invalid(
                    "\(declaration.id) declares its contexts beneath "
                        + "\(location.intermediateLevels) intermediate level(s) of "
                        + "\(declaration.root), but one sits beneath \(misplaced.depth): "
                        + misplaced.path.string)
            }
            let (live, unreachable) = storage.entries.partitioned { reachable.contains($0.path) }
            let kept = scope == .explicitPrune ? 0 : Int(retaining)
            let ordered = newestFirst(unreachable)
            return live.map {
                StorageDecision(
                    object: object(.identityContext, $0), reclaimable: false,
                    reason: "reachable from a planned task")
            }
                + ordered.prefix(kept).map {
                    StorageDecision(
                        object: object(.identityContext, $0), reclaimable: false,
                        reason: "within the \(retaining) most recent unreachable contexts")
                }
                + ordered.dropFirst(kept).map {
                    StorageDecision(
                        object: object(.identityContext, $0), reclaimable: true,
                        reason: "unreachable from every planned task")
                }
        case .boundedHistory(let maximumEntries):
            guard declaration.storageClass != .runRecord else { return [] }
            let ordered = newestFirst(storage.entries)
            return ordered.prefix(Int(maximumEntries)).map {
                StorageDecision(
                    object: object(.historyEntry, $0), reclaimable: false,
                    reason: "within the \(maximumEntries) most recent entries")
            }
                + ordered.dropFirst(Int(maximumEntries)).map {
                    StorageDecision(
                        object: object(.historyEntry, $0), reclaimable: true,
                        reason: "beyond the \(maximumEntries) most recent entries")
                }
        case .keepActiveAndRollback(let rollbackCount):
            guard declaration.storageClass == .generation,
                declaration.activeGenerationLink != nil,
                declaration.generationNaming != nil
            else {
                throw StorageCatalogFailure.invalid(
                    "generation retention requires generation storage with an active link "
                        + "and a naming contract: \(declaration.id)")
            }
            let (active, inactive) = storage.entries.partitioned {
                $0.name == storage.activeGenerationName
            }
            let ordered = newestFirst(inactive)
            return active.map {
                StorageDecision(
                    object: object(.generation, $0), reclaimable: false, reason: "active")
            }
                + ordered.prefix(Int(rollbackCount)).map {
                    StorageDecision(
                        object: object(.generation, $0), reclaimable: false,
                        reason: "rollback")
                }
                + ordered.dropFirst(Int(rollbackCount)).map {
                    StorageDecision(
                        object: object(.generation, $0), reclaimable: true,
                        reason: "beyond the \(rollbackCount) rollback generation(s)")
                }
                + storage.interruptedCandidates.map {
                    StorageDecision(
                        object: object(.interruptedCandidate, $0), reclaimable: true,
                        reason: "interrupted candidate")
                }
        case .protected, .explicitClean, .singleWorkingSet, .toolManagedLimit:
            return []
        }
    }

    /// Newest first; equal or unknown times fall back to path order, so a plan
    /// is a function of its inventory.
    private static func newestFirst(_ entries: [StorageEntry]) -> [StorageEntry] {
        entries.sorted {
            let left = $0.modified ?? .distantPast
            let right = $1.modified ?? .distantPast
            return left != right ? left > right : $0.path.string < $1.path.string
        }
    }
}

extension Array {
    fileprivate func partitioned(
        by predicate: (Element) -> Bool
    ) -> (matching: [Element], rest: [Element]) {
        (filter(predicate), filter { !predicate($0) })
    }
}
