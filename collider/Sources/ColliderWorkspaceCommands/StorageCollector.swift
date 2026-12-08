import ColliderCore
import Foundation
import SystemPackage

/// One selected target that would not be removed, and the path that refused.
struct StorageRemovalFailure: Error, Sendable {
    let owner: String
    let target: FilePath
    let offendingPath: FilePath
    let underlying: any Error

    var description: String {
        var line = "\(owner): \(target)"
        if offendingPath != target {
            line += "\n    refused at: \(offendingPath)"
        }
        if let attributes = try? FileManager.default.attributesOfItem(
            atPath: offendingPath.string),
            let mode = attributes[.posixPermissions] as? NSNumber,
            let owner = attributes[.ownerAccountName] as? String
        {
            line += "\n    mode \(String(mode.intValue, radix: 8)) owner \(owner)"
        }
        return line + "\n    \(underlying)"
    }
}

/// Every target a collection could not remove, raised once the rest are gone.
struct StorageRemovalFailures: Error, CustomStringConvertible, Sendable {
    let failures: [StorageRemovalFailure]

    var description: String {
        "\(failures.count) selected storage target(s) could not be removed; "
            + "every other target was collected\n"
            + failures.map { "  " + $0.description }.joined(separator: "\n")
    }
}

enum StorageCollectionRefusal: Error, CustomStringConvertible, Equatable, Sendable {
    case traversal(FilePath)
    case outsideRoot(FilePath, root: FilePath)
    case symbolicLink(FilePath)
    case changedAfterPlanning(FilePath)

    var description: String {
        switch self {
        case .traversal(let path): "refusing a path that traverses upward: \(path)"
        case .outsideRoot(let path, let root):
            "refusing \(path): not strictly beneath its declared root \(root)"
        case .symbolicLink(let path): "refusing a symbolic link: \(path)"
        case .changedAfterPlanning(let path): "refusing \(path): it changed after planning"
        }
    }
}

/// Removes what a plan reclaims, validating each target against what the
/// inventory saw immediately before removing it.
///
/// One target that will not go never holds the rest hostage: every other
/// target is collected, and what refused is reported at the end.
struct StorageCollector {
    func collect(_ decisions: [StorageDecision]) -> (
        removed: [StorageObject], failures: [StorageRemovalFailure]
    ) {
        var removed: [StorageObject] = []
        var failures: [StorageRemovalFailure] = []
        for decision in decisions where decision.reclaimable {
            do {
                try remove(decision.object)
                removed.append(decision.object)
            } catch let failure as StorageRemovalFailure {
                failures.append(failure)
            } catch {
                failures.append(
                    StorageRemovalFailure(
                        owner: decision.object.owner, target: decision.object.entry.path,
                        offendingPath: decision.object.entry.path, underlying: error))
            }
        }
        return (removed, failures)
    }

    func remove(_ object: StorageObject) throws {
        let path = try validate(object)
        guard let path else { return }
        do {
            try FileManager.default.removeItem(atPath: path.string)
        } catch {
            // Descend to learn which entry refuses and why, taking the tree
            // down as far as it will go on the way.
            let offending = firstUnremovableDescendant(of: path)
            if offending == nil,
                (try? FileManager.default.removeItem(atPath: path.string)) != nil
            {
                return
            }
            throw StorageRemovalFailure(
                owner: object.owner, target: path,
                offendingPath: offending?.path ?? path,
                underlying: offending?.error ?? error)
        }
    }

    /// The path to remove, nil when it is already gone, or a refusal.
    func validate(_ object: StorageObject) throws -> FilePath? {
        let target = object.entry.path
        if target.components.contains(where: { $0.kind == .parentDirectory }) {
            throw StorageCollectionRefusal.traversal(target)
        }
        let root = resolved(object.containmentRoot)
        let path = target.lexicallyNormalized()
        guard path != root, path.isContained(in: root),
            resolved(path.removingLastComponent()).isContained(in: root)
        else {
            throw StorageCollectionRefusal.outsideRoot(target, root: root)
        }
        guard let observed = StorageEntry.observe(path) else { return nil }
        if isSymbolicLink(path) { throw StorageCollectionRefusal.symbolicLink(path) }
        if object.entry.fileID != nil || object.entry.modified != nil,
            observed.fileID != object.entry.fileID || observed.modified != object.entry.modified
        {
            throw StorageCollectionRefusal.changedAfterPlanning(path)
        }
        return path
    }

    /// The path a removal actually refused, found by removing the tree entry
    /// by entry, deepest first, rather than predicting which entry refuses.
    private func firstUnremovableDescendant(
        of path: FilePath
    ) -> (path: FilePath, error: any Error)? {
        let manager = FileManager.default
        guard
            let walker = manager.enumerator(
                at: URL(fileURLWithPath: path.string),
                includingPropertiesForKeys: nil)
        else { return nil }
        let entries = walker.allObjects.compactMap { $0 as? URL }
            .sorted { $0.pathComponents.count > $1.pathComponents.count }
        var first: (path: FilePath, error: any Error)?
        var refused = 0
        for entry in entries {
            do {
                try manager.removeItem(at: entry)
            } catch {
                refused += 1
                if first == nil { first = (FilePath(entry.path), error) }
            }
        }
        if let first, refused > 1 {
            return (
                first.path,
                StorageCatalogFailure.invalid(
                    "\(refused) entries refused; first: \(first.path): \(first.error)")
            )
        }
        return first
    }
}
