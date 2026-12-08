import ColliderCore
import ColliderPersistence
import ColliderRuntime
import Foundation
import SystemPackage

struct StorageStatusRecord: Codable, Equatable {
    let id: String
    let owner: String
    let storageClass: StorageClass
    let path: String
    let allocatedBytes: UInt64?
    let reclaimableBytes: UInt64?
    let retentionPolicy: StorageRetentionPolicy
    let residency: String?
    let state: String
}

private struct StorageStatusReport: Codable {
    let hostFilesystem: HostFilesystemStatusRecord?
    let totals: StorageTotalsRecord
    let storage: [StorageStatusRecord]
    let persistentWorkspaces: [PersistentWorkspaceStatusRecord]
    let unknownPaths: [String]
}

/// What Collider's state weighs on this host, summed from the two disjoint
/// sources that hold it: declared roots and persistent workspace directories.
/// Per-root detail answers where a byte went; this answers whether the host is
/// running out.
///
/// Both require a recursive walk, so the byte figures are absent unless the
/// caller asked for them, and `accountedBytes` then reports only what was
/// actually counted.
private struct StorageTotalsRecord: Codable {
    let declaredRootBytes: UInt64?
    let workspaceCount: Int
    let workspaceAllocatedBytes: UInt64?
    let accountedBytes: UInt64
}

private struct HostFilesystemStatusRecord: Codable {
    let path: String
    let totalBytes: UInt64
    let availableBytes: UInt64
}

/// A persistent workspace directory in the store, and the declaration that
/// claims it, when one does.
private struct PersistentWorkspaceStatusRecord: Codable {
    let name: String
    let identity: PersistentWorkspaceIdentity?
    let allocatedBytes: UInt64?
    let retentionPolicy: StorageRetentionPolicy?
    let residency: String?
    let state: String
}

struct StorageRemovalTarget: Codable, Equatable, Sendable {
    let id: String
    let path: String
    let allocatedBytes: UInt64
}

struct StorageAllocationMeasurement: Equatable, Sendable {
    let allocatedBytes: UInt64
    let reclaimableBytes: UInt64
}

struct PersistentWorkspaceRemovalTarget: Codable, Equatable, Sendable {
    let name: String
    let path: String
    let allocatedBytes: UInt64
}

struct CleanResult: Codable, Equatable, Sendable {
    let component: String
    let targets: [StorageRemovalTarget]
    let persistentWorkspaces: [PersistentWorkspaceRemovalTarget]
    let selectedAllocatedBytes: UInt64
    let recoveredBytes: UInt64?
    let dryRun: Bool
}

struct PruneResult: Codable, Equatable, Sendable {
    let removedRuns: [String]
    let targets: [StorageRemovalTarget]
    let persistentWorkspaces: [PersistentWorkspaceRemovalTarget]
    let selectedAllocatedBytes: UInt64
    let recoveredBytes: UInt64?
    let dryRun: Bool
}

/// `cache status`, `cache prune`, `clean`, and the collection that follows a
/// successful graph command: each takes a ``StorageInventory``, asks
/// ``StorageRetentionPlanner`` what to keep, hands the rest to
/// ``StorageCollector``, and renders the result without deciding it.
struct StorageCommands {
    let context: WorkspaceContext
    let catalog: ComponentCatalog

    private var storageDeclarations: [StorageDeclaration] { catalog.storage }
    private var workspaceRoot: FilePath { context.cacheRoot.appending("workspaces") }

    /// Removes a component's explicitly cleanable storage, or one declaration
    /// of it.
    ///
    /// Naming one declaration is how an artifact is produced a second time: a
    /// working set is replaced in place, so discarding exactly it makes the
    /// next build produce independently, which comparing bytes requires.
    func clean(
        component selection: String,
        storage storageSelection: String? = nil,
        dryRun: Bool
    ) async throws {
        try validateStorageDeclarations()
        guard
            let component = catalog.components.first(where: {
                $0.descriptor.canonicalName == selection
                    || $0.descriptor.aliases.contains(selection)
            })
        else {
            throw WorkspaceFailure.message("unknown component '\(selection)'")
        }
        let declarations = component.storage
            .filter {
                $0.retentionPolicy.allowsExplicitClean
                    && (storageSelection == nil || $0.id == storageSelection)
            }
            .sorted { $0.id < $1.id }
        let consumers = workspaceConsumers()
        let workspaceDeclarations = component.persistentWorkspaces.filter {
            $0.retentionPolicy.allowsExplicitClean
                && consumers[$0.identity.directoryName] == Set([component.descriptor.id])
                && (storageSelection == nil || $0.identity.key == storageSelection)
        }
        if let storageSelection, declarations.isEmpty, workspaceDeclarations.isEmpty {
            throw WorkspaceFailure.message(
                "component '\(component.descriptor.canonicalName)' declares no "
                    + "explicitly cleanable storage '\(storageSelection)'")
        }
        guard !declarations.isEmpty || !workspaceDeclarations.isEmpty else {
            throw WorkspaceFailure.message(
                "component '\(component.descriptor.canonicalName)' has no explicitly cleanable storage"
            )
        }
        var locks = Set<TaskLock>()
        for declaration in declarations {
            let declarationLocks = try catalog.workflowLocks(for: declaration)
            guard !declarationLocks.isEmpty else {
                throw StorageCatalogFailure.invalid(
                    "cleanable storage has no producer lock: \(declaration.id)")
            }
            locks.formUnion(declarationLocks)
        }
        for workspace in workspaceDeclarations {
            locks.insert(
                .persistentWorkspace(workspace.identity, stateRoot: context.taskStateRoot))
        }
        let targets = try declarations.map { declaration in
            StorageRemovalTarget(
                id: declaration.id,
                path: declaration.root.string,
                allocatedBytes: try allocatedSize(URL(fileURLWithPath: declaration.root.string)))
        }
        let workspaceNames = Set(workspaceDeclarations.map(\.identity.directoryName))
        let selectedWorkspaces: @Sendable () throws -> [StorageObject] = {
            [workspaceRoot] in
            try directories(in: workspaceRoot)
                .filter { workspaceNames.contains($0.lastComponent?.string ?? "") }
                .compactMap(StorageEntry.observe)
                .map {
                    StorageObject(
                        kind: .workspace, owner: $0.name, entry: $0,
                        containmentRoot: workspaceRoot)
                }
        }
        if dryRun {
            try emit(
                cleanResult(
                    component: component.descriptor.canonicalName, targets: targets,
                    workspaces: try workspaceRecords(selectedWorkspaces()),
                    recoveredBytes: nil, dryRun: true))
            return
        }
        let availableBefore = hostFilesystemStatus()?.availableBytes
        let workspaces = try await context.runtime.withTaskLocks(
            locks,
            stateRoot: context.taskStateRoot,
            purpose: "clean \(component.descriptor.canonicalName) storage"
        ) {
            let workspaces = try selectedWorkspaces()
            let records = try workspaceRecords(workspaces)
            for declaration in declarations {
                try removeDeclaredRoot(declaration)
            }
            for workspace in workspaces {
                try StorageCollector().remove(workspace)
            }
            return records
        }
        try emit(
            cleanResult(
                component: component.descriptor.canonicalName, targets: targets,
                workspaces: workspaces,
                recoveredBytes: recoveredBytes(since: availableBefore), dryRun: false))
    }

    func status(measureAllocations: Bool = false) async throws {
        try validateStorageDeclarations()
        let inventory = try await StorageInventory.take(context: context, catalog: catalog)
        let decisions = try StorageRetentionPlanner.plan(inventory, scope: .explicitPrune)
        var reclaimable: [String: [FilePath]] = [:]
        for decision in decisions where decision.reclaimable && decision.object.kind != .workspace {
            let owner =
                decision.object.kind == .runRecord
                ? storageDeclarations.first { $0.storageClass == .runRecord }?.id
                : decision.object.owner
            if let owner { reclaimable[owner, default: []].append(decision.object.entry.path) }
        }
        // Measured only on request: walking a terabyte-scale store to print a
        // number is a cost the question does not justify.
        let measurements: [String: StorageAllocationMeasurement] =
            measureAllocations
            ? try await allocationMeasurements(
                declarations: storageDeclarations,
                reclaimableTargets: reclaimable.mapValues {
                    $0.map { URL(fileURLWithPath: $0.string) }
                })
            : [:]
        let workspaces = try inventory.workspaces.map { workspace in
            let declaration = inventory.declaredWorkspaces[workspace.name]
            return PersistentWorkspaceStatusRecord(
                name: workspace.name,
                identity: declaration?.identity,
                allocatedBytes: measureAllocations
                    ? try allocatedSize(URL(fileURLWithPath: workspace.path.string)) : nil,
                retentionPolicy: declaration?.retentionPolicy,
                residency: declaration?.residency?.description,
                state: declaration?.retentionPolicy.isProtected == true
                    ? "protected"
                    : declaration != nil ? "retained" : "reclaimable")
        }
        let records = storageDeclarations.map { declaration in
            let exists = FileManager.default.fileExists(atPath: declaration.root.string)
            let measurement = measurements[declaration.id]
            let targets = reclaimable[declaration.id] ?? []
            return StorageStatusRecord(
                id: declaration.id,
                owner: declaration.owner.rawValue,
                storageClass: declaration.storageClass,
                path: declaration.root.string,
                allocatedBytes: exists ? measurement?.allocatedBytes : 0,
                reclaimableBytes: targets.isEmpty ? 0 : measurement?.reclaimableBytes,
                retentionPolicy: declaration.retentionPolicy,
                residency: declaration.residency?.description,
                state: storageState(
                    declaration: declaration, exists: exists,
                    hasReclaimableStorage: !targets.isEmpty))
        }.sorted { $0.id < $1.id }
        try emit(
            StorageStatusReport(
                hostFilesystem: hostFilesystemStatus(),
                totals: storageTotals(
                    storage: records, measuredDeclaredRoots: measureAllocations,
                    persistentWorkspaces: workspaces),
                storage: records,
                persistentWorkspaces: workspaces,
                unknownPaths: unknownOwnedPaths()))
    }

    func prune(dryRun: Bool) async throws {
        try validateStorageDeclarations()
        let pruneLock: ColliderFileLock? =
            dryRun
            ? nil
            : try ColliderFileLock(
                path: context.lockRoot.appending("cache-prune.lock"),
                purpose: "Collider-owned storage pruning",
                waitForExistingOwner: false)
        defer { withExtendedLifetime(pruneLock) {} }
        let availableBefore = hostFilesystemStatus()?.availableBytes
        let selected: [StorageObject]
        var failures: [StorageRemovalFailure] = []
        if dryRun {
            selected = try await plannedReclaimable(scope: .explicitPrune).map(\.object)
        } else {
            var locks = Set<TaskLock>()
            for declaration in storageDeclarations
            where declaration.retentionPolicy.hasAutomaticPruneTargets {
                locks.formUnion(try catalog.workflowLocks(for: declaration))
            }
            let measured: [(StorageObject, UInt64)]
            (measured, failures) = try await context.runtime.withTaskLocks(
                locks, stateRoot: context.taskStateRoot, purpose: "declared storage pruning"
            ) {
                let decisions = try await plannedReclaimable(scope: .explicitPrune)
                let sizes = try decisions.map {
                    (
                        $0.object,
                        try allocatedSize(URL(fileURLWithPath: $0.object.entry.path.string))
                    )
                }
                let result = StorageCollector().collect(decisions)
                let removed = Set(result.removed)
                return (sizes.filter { removed.contains($0.0) }, result.failures)
            }
            try emit(
                pruneResult(measured, recovered: recoveredBytes(since: availableBefore)))
            guard failures.isEmpty else { throw StorageRemovalFailures(failures: failures) }
            return
        }
        try emit(
            pruneResult(
                try selected.map {
                    ($0, try allocatedSize(URL(fileURLWithPath: $0.entry.path.string)))
                },
                recovered: nil))
    }

    /// Bring the store within its declarations after a graph command succeeded.
    ///
    /// After, not before: a run never trims a directory it is about to write
    /// into, and a failed command collects nothing, so its state stays for
    /// diagnosis. Reachability outranks every count: a context a planned task
    /// reads is never a candidate. A target that refuses is left for an
    /// explicit prune to report; a declaration that cannot describe its own
    /// storage stops the command, since the same fault would make every prune
    /// silently collect nothing.
    func collectAfterSuccessfulRun() async throws {
        _ = StorageCollector().collect(try await plannedReclaimable(scope: .afterSuccessfulRun))
    }

    private func plannedReclaimable(scope: StorageCollectionScope) async throws -> [StorageDecision]
    {
        try StorageRetentionPlanner.plan(
            try await StorageInventory.take(context: context, catalog: catalog), scope: scope
        ).filter(\.reclaimable)
    }

    private func pruneResult(
        _ objects: [(StorageObject, UInt64)], recovered: UInt64?
    ) -> PruneResult {
        PruneResult(
            removedRuns: objects.filter { $0.0.kind == .runRecord }.map(\.0.owner),
            targets: objects.filter { $0.0.kind != .runRecord && $0.0.kind != .workspace }.map {
                StorageRemovalTarget(
                    id: $0.0.owner, path: $0.0.entry.path.string, allocatedBytes: $0.1)
            }.sorted { $0.path < $1.path },
            persistentWorkspaces: objects.filter { $0.0.kind == .workspace }.map {
                PersistentWorkspaceRemovalTarget(
                    name: $0.0.owner, path: $0.0.entry.path.string, allocatedBytes: $0.1)
            },
            selectedAllocatedBytes: objects.reduce(0) { $0 &+ $1.1 },
            recoveredBytes: recovered,
            dryRun: recovered == nil)
    }

    private func workspaceRecords(
        _ workspaces: [StorageObject]
    ) throws -> [PersistentWorkspaceRemovalTarget] {
        try workspaces.map {
            PersistentWorkspaceRemovalTarget(
                name: $0.owner, path: $0.entry.path.string,
                allocatedBytes: try allocatedSize(URL(fileURLWithPath: $0.entry.path.string)))
        }
    }

    private func workspaceConsumers() -> [String: Set<ComponentID>] {
        var consumers: [String: Set<ComponentID>] = [:]
        for component in catalog.components {
            for workspace in component.persistentWorkspaces {
                consumers[workspace.identity.directoryName, default: []]
                    .insert(component.descriptor.id)
            }
        }
        return consumers
    }

    private func validateStorageDeclarations() throws {
        try StorageCatalog.validate(
            storageDeclarations,
            forbiddenRemovalRoots: [
                FilePath("/"), context.root,
                context.cacheRoot, context.hostBuildRoot,
                context.artifactRoot, context.logRoot,
                FilePath(FileManager.default.homeDirectoryForCurrentUser),
            ])
        try StorageCatalog.validateProducers(storageDeclarations, tasks: catalog.tasks)
    }

    private func unknownOwnedPaths() -> [String] {
        let declaredRoots = storageDeclarations.map { $0.root.normalizedForComparison() }
        let ownershipRoots = Set([
            context.cacheRoot.normalizedForComparison(),
            context.hostBuildRoot.normalizedForComparison(),
            context.artifactRoot.normalizedForComparison(),
            context.logRoot.normalizedForComparison(),
        ])
        var unknown = Set<String>()
        for root in ownershipRoots {
            guard
                let children = try? FileManager.default.contentsOfDirectory(
                    at: URL(fileURLWithPath: root.string),
                    includingPropertiesForKeys: nil,
                    options: [])
            else { continue }
            for childURL in children {
                let child = FilePath(childURL.path).normalizedForComparison()
                let belongsToDeclaration = declaredRoots.contains {
                    child.overlaps($0)
                }
                if !belongsToDeclaration { unknown.insert(child.string) }
            }
        }
        return unknown.sorted()
    }

    private func removeDeclaredRoot(_ declaration: StorageDeclaration) throws {
        let root = declaration.root.normalizedForComparison()
        let safetyRoot = declaration.safetyRoot.normalizedForComparison()
        guard root != safetyRoot, root.isContained(in: safetyRoot) else {
            throw StorageCatalogFailure.invalid(
                "refusing to clean unsafe storage root: \(declaration.id)")
        }
        guard FileManager.default.fileExists(atPath: root.string) else { return }
        try FileManager.default.removeItem(atPath: root.string)
    }

    private func allocationMeasurements(
        declarations: [StorageDeclaration],
        reclaimableTargets: [String: [URL]]
    ) async throws -> [String: StorageAllocationMeasurement] {
        let declaredRoots = declarations.map {
            $0.root.normalizedForComparison()
        }
        var result: [String: StorageAllocationMeasurement] = [:]
        let sortedDeclarations = declarations.sorted(by: { $0.id < $1.id })
        let phase = try await context.hostPhases.begin(
            "measuring storage allocation",
            totalItems: sortedDeclarations.count)
        do {
            for (index, declaration) in sortedDeclarations.enumerated() {
                try Task.checkCancellation()
                let root = declaration.root.normalizedForComparison()
                let exclusions = declaredRoots.filter {
                    $0 != root && $0.isContained(in: root)
                }
                result[declaration.id] = try allocatedSize(
                    URL(fileURLWithPath: root.string),
                    excluding: exclusions,
                    reclaimableRoots: (reclaimableTargets[declaration.id] ?? []).map {
                        FilePath($0.path).normalizedForComparison()
                    })
                try await context.hostPhases.advance(
                    phase,
                    completedItems: index + 1,
                    totalItems: sortedDeclarations.count)
            }
            try await context.hostPhases.finish(phase)
            return result
        } catch {
            try? await context.hostPhases.fail(phase)
            throw error
        }
    }

    private func cleanResult(
        component: String,
        targets: [StorageRemovalTarget],
        workspaces: [PersistentWorkspaceRemovalTarget],
        recoveredBytes: UInt64?,
        dryRun: Bool
    ) -> CleanResult {
        CleanResult(
            component: component,
            targets: targets,
            persistentWorkspaces: workspaces,
            selectedAllocatedBytes: targets.reduce(0) { $0 &+ $1.allocatedBytes }
                &+ workspaces.reduce(0) { $0 &+ $1.allocatedBytes },
            recoveredBytes: recoveredBytes,
            dryRun: dryRun)
    }

    private func recoveredBytes(since availableBefore: UInt64?) -> UInt64? {
        guard let availableBefore,
            let availableAfter = hostFilesystemStatus()?.availableBytes
        else { return nil }
        return availableAfter > availableBefore ? availableAfter - availableBefore : 0
    }

    private func storageTotals(
        storage: [StorageStatusRecord],
        measuredDeclaredRoots: Bool,
        persistentWorkspaces: [PersistentWorkspaceStatusRecord]
    ) -> StorageTotalsRecord {
        let declaredRootBytes: UInt64? =
            measuredDeclaredRoots
            ? storage.reduce(UInt64(0)) { $0 &+ ($1.allocatedBytes ?? 0) }
            : nil
        let workspaceAllocated: UInt64? =
            persistentWorkspaces.contains { $0.allocatedBytes == nil }
            ? nil
            : persistentWorkspaces.reduce(UInt64(0)) { $0 &+ ($1.allocatedBytes ?? 0) }
        return StorageTotalsRecord(
            declaredRootBytes: declaredRootBytes,
            workspaceCount: persistentWorkspaces.count,
            workspaceAllocatedBytes: workspaceAllocated,
            accountedBytes: (declaredRootBytes ?? 0) &+ (workspaceAllocated ?? 0))
    }

    private func storageState(
        declaration: StorageDeclaration,
        exists: Bool,
        hasReclaimableStorage: Bool
    ) -> String {
        if hasReclaimableStorage { return "reclaimable" }
        if let link = declaration.activeGenerationLink,
            FileManager.default.fileExists(atPath: link.string)
        {
            return "active"
        }
        if declaration.retentionPolicy.isProtected { return "protected" }
        return exists ? "reusable" : "missing"
    }

    /// The filesystem holding the storage this report concerns.
    ///
    /// Not the invoking account's home: the storage reported here is the build
    /// store, which on a provisioned host belongs to no home at all. Reporting
    /// the home's filesystem names a volume the reader did not ask about, and
    /// answers with its free space wherever the two differ.
    private func hostFilesystemStatus() -> HostFilesystemStatusRecord? {
        let root = context.cacheRoot
        guard
            let attributes = try? FileManager.default.attributesOfFileSystem(
                forPath: root.string),
            let total = attributes[.systemSize] as? NSNumber,
            let available = attributes[.systemFreeSize] as? NSNumber
        else { return nil }
        return HostFilesystemStatusRecord(
            path: root.string,
            totalBytes: total.uint64Value,
            availableBytes: available.uint64Value)
    }

    private func emit(_ report: StorageStatusReport) throws {
        var lines: [String] = []
        if let filesystem = report.hostFilesystem {
            lines.append(
                "host-filesystem: \(formatted(filesystem.availableBytes)) available / "
                    + "\(formatted(filesystem.totalBytes)) total")
            lines.append("  \(filesystem.path)")
        }
        lines += totalsLines(report.totals)
        for entry in report.storage {
            let allocation =
                entry.allocatedBytes.map(formatted)
                ?? "allocation not measured"
            let reclaimable: String
            if let reclaimableBytes = entry.reclaimableBytes,
                reclaimableBytes > 0
            {
                reclaimable = ", \(formatted(reclaimableBytes)) reclaimable"
            } else if entry.state == "reclaimable",
                entry.reclaimableBytes == nil
            {
                reclaimable = ", reclaimable allocation not measured"
            } else {
                reclaimable = ""
            }
            lines.append(
                "\(entry.id): \(entry.state), \(allocation)\(reclaimable)"
            )
            lines.append(
                "  \(entry.storageClass.rawValue) · \(entry.owner) · \(entry.retentionPolicy.name)"
                    + (entry.residency.map { " · \($0)" } ?? "")
            )
            lines.append("  \(entry.path)")
            lines.append("  \(entry.retentionPolicy.description)")
        }
        for workspace in report.persistentWorkspaces {
            let allocation =
                workspace.allocatedBytes.map { "\(formatted($0)) allocated" }
                ?? "allocation not measured"
            lines.append(
                "persistent-workspace:\(workspace.name): \(workspace.state), \(allocation)")
            if let identity = workspace.identity {
                let target = identity.artifactTarget
                lines.append(
                    "  "
                        + (target.map {
                            "\($0.operatingSystem.rawValue)/\($0.architecture.rawValue)"
                        } ?? "any target")
                        + " · "
                        + identity.role
                        + (workspace.retentionPolicy.map { " · \($0.name)" } ?? "")
                        + (workspace.residency.map { " · \($0)" } ?? ""))
            }
        }
        for path in report.unknownPaths {
            lines.append("unknown: \(path)")
        }
        try context.console.report(report, text: lines.joined(separator: "\n"))
    }

    /// The headline the per-root detail cannot give: what Collider holds in
    /// total, and how that compares to the disk it holds it on.
    private func totalsLines(_ totals: StorageTotalsRecord) -> [String] {
        var components: [String] = []
        if let declared = totals.declaredRootBytes {
            components.append("declared roots \(formatted(declared))")
        }
        if let allocated = totals.workspaceAllocatedBytes {
            components.append("\(totals.workspaceCount) workspaces \(formatted(allocated))")
        } else if totals.workspaceCount > 0 {
            components.append("\(totals.workspaceCount) workspaces")
        }
        guard !components.isEmpty else { return [] }
        let unmeasured =
            totals.declaredRootBytes == nil
            ? ", declared roots not measured; pass --measure-allocations" : ""
        // A measured zero and an unmeasurable total are different facts, and
        // reporting the second as "0 B" would describe a terabyte-scale host as
        // empty.
        let measuredAnything =
            totals.declaredRootBytes != nil || totals.workspaceAllocatedBytes != nil
        let headline =
            measuredAnything
            ? "storage-total: \(formatted(totals.accountedBytes)) accounted\(unmeasured)"
            : "storage-total: nothing measurable from this account\(unmeasured)"
        return [
            headline,
            "  " + components.joined(separator: " · "),
        ]
    }

    private func emit(_ result: PruneResult) throws {
        let action = result.dryRun ? "would remove" : "removed"
        var lines = [
            "cache prune: \(action) \(result.removedRuns.count) run(s), "
                + "\(result.targets.count) declared storage target(s), "
                + "\(result.persistentWorkspaces.count) orphaned workspace(s), "
                + "\(formatted(result.selectedAllocatedBytes)) selected allocation"
        ]
        if let recoveredBytes = result.recoveredBytes {
            lines.append("  \(formatted(recoveredBytes)) physical space recovered")
        }
        for run in result.removedRuns { lines.append("  run \(run)") }
        for target in result.targets {
            lines.append("  \(target.id): \(target.path)")
        }
        for workspace in result.persistentWorkspaces {
            lines.append("  persistent-workspace: \(workspace.path)")
        }
        try context.console.report(result, text: lines.joined(separator: "\n"))
    }

    private func emit(_ result: CleanResult) throws {
        let action = result.dryRun ? "would remove" : "removed"
        var lines = [
            "clean \(result.component): \(action) \(result.targets.count) declared root(s), "
                + "\(result.persistentWorkspaces.count) persistent workspace(s), "
                + "\(formatted(result.selectedAllocatedBytes)) selected allocation"
        ]
        if let recoveredBytes = result.recoveredBytes {
            lines.append("  \(formatted(recoveredBytes)) physical space recovered")
        }
        for target in result.targets {
            lines.append("  \(target.id): \(target.path)")
        }
        for workspace in result.persistentWorkspaces {
            lines.append("  persistent-workspace: \(workspace.path)")
        }
        try context.console.report(result, text: lines.joined(separator: "\n"))
    }
}

private func allocatedSize(_ root: URL) throws -> UInt64 {
    try allocatedSize(
        root,
        excluding: [],
        reclaimableRoots: []
    ).allocatedBytes
}

private func allocatedSize(
    _ root: URL,
    excluding excludedRoots: [FilePath],
    reclaimableRoots: [FilePath]
) throws -> StorageAllocationMeasurement {
    try Task.checkCancellation()
    guard FileManager.default.fileExists(atPath: root.path) else {
        return StorageAllocationMeasurement(
            allocatedBytes: 0,
            reclaimableBytes: 0)
    }
    let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]
    guard
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in false })
    else {
        return StorageAllocationMeasurement(
            allocatedBytes: 0,
            reclaimableBytes: 0)
    }
    var total: UInt64 = 0
    var reclaimable: UInt64 = 0
    for case let url as URL in enumerator {
        try Task.checkCancellation()
        let path = FilePath(url.path).normalizedForComparison()
        if excludedRoots.contains(path) {
            enumerator.skipDescendants()
            continue
        }
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: Set(keys))
        } catch  where isMissingFile(error) {
            continue
        }
        guard values.isRegularFile == true else { continue }
        let bytes = UInt64(values.fileAllocatedSize ?? values.fileSize ?? 0)
        total &+= bytes
        if reclaimableRoots.contains(where: {
            path == $0 || path.isContained(in: $0)
        }) {
            reclaimable &+= bytes
        }
    }
    return StorageAllocationMeasurement(
        allocatedBytes: total,
        reclaimableBytes: reclaimable)
}

private func isMissingFile(_ error: any Error) -> Bool {
    let error = error as NSError
    return
        (error.domain == NSCocoaErrorDomain
        && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError))
        || (error.domain == NSPOSIXErrorDomain
            && error.code == Int(POSIXErrorCode.ENOENT.rawValue))
}

private func formatted(_ bytes: UInt64) -> String {
    let units = ["B", "KiB", "MiB", "GiB", "TiB"]
    var value = Double(bytes)
    var index = 0
    while value >= 1_024, index < units.count - 1 {
        value /= 1_024
        index += 1
    }
    guard index > 0 else { return "\(bytes) \(units[index])" }
    let tenths = Int((value * 10).rounded())
    return "\(tenths / 10).\(tenths % 10) \(units[index])"
}
