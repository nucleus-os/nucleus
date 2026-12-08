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

/// One selected target that would not be removed, and the path that refused.
struct StorageRemovalFailure: Error, Sendable {
    let declaration: String
    let target: FilePath
    let offendingPath: FilePath
    let underlying: any Error

    var description: String {
        var line = "\(declaration): \(target)"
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

/// Every target a prune could not remove, raised once the rest are collected.
struct StorageRemovalFailures: Error, CustomStringConvertible, Sendable {
    let failures: [StorageRemovalFailure]

    var description: String {
        "\(failures.count) selected storage target(s) could not be removed; "
            + "every other target was collected\n"
            + failures.map { "  " + $0.description }.joined(separator: "\n")
    }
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

private struct PersistentWorkspaceUsage {
    let declaration: PersistentWorkspaceDeclaration
    var consumers: Set<ComponentID>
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

struct RepositoryCache {
    let context: WorkspaceContext
    let catalog: ComponentCatalog

    init(context: WorkspaceContext, catalog: ComponentCatalog) {
        self.context = context
        self.catalog = catalog
    }

    private var storageDeclarations: [StorageDeclaration] { catalog.storage }

    /// Removes a component's explicitly cleanable storage, or one declaration
    /// of it.
    ///
    /// Naming one declaration is how an artifact is produced a second time. A
    /// working set is replaced in place, so a build reuses it and never has an
    /// opportunity to disagree with itself; discarding exactly the working set
    /// makes the next build produce independently, which is what comparing
    /// bytes requires. Selecting one also keeps a component whose other
    /// declarations are unreachable from blocking that.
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
        let workspaceUsage = try persistentWorkspaceUsage()
        let workspaceDeclarations = component.persistentWorkspaces.filter {
            $0.retentionPolicy.allowsExplicitClean
                && workspaceUsage[$0.identity]?.consumers == Set([component.descriptor.id])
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
                .persistentWorkspace(
                    workspace.identity,
                    stateRoot: context.taskStateRoot))
        }
        let targets = try declarations.map { declaration in
            StorageRemovalTarget(
                id: declaration.id,
                path: declaration.root.string,
                allocatedBytes: try allocatedSize(
                    URL(fileURLWithPath: declaration.root.string)))
        }
        if dryRun {
            let workspaces = try workspaceTargets(
                named: Set(workspaceDeclarations.map(\.identity.directoryName)))
            try emit(
                cleanResult(
                    component: component.descriptor.canonicalName,
                    targets: targets,
                    workspaces: workspaces,
                    recoveredBytes: nil,
                    dryRun: true))
            return
        }
        let availableBefore = hostFilesystemStatus()?.availableBytes
        let workspaces = try await context.runtime.withTaskLocks(
            locks,
            stateRoot: context.taskStateRoot,
            purpose: "clean \(component.descriptor.canonicalName) storage"
        ) {
            let workspaces = try workspaceTargets(
                named: Set(workspaceDeclarations.map(\.identity.directoryName)))
            for declaration in declarations {
                try removeDeclaredRoot(declaration)
            }
            try removeWorkspaces(workspaces)
            return workspaces
        }
        try emit(
            cleanResult(
                component: component.descriptor.canonicalName,
                targets: targets,
                workspaces: workspaces,
                recoveredBytes: recoveredBytes(since: availableBefore),
                dryRun: false))
    }

    func status(measureAllocations: Bool = false) async throws {
        try validateStorageDeclarations()
        let declarations = storageDeclarations
        let reclaimableRuns = await RunRegistry(
            root: context.logRoot.appending("runs")
        )
        .reclaimableRuns(keeping: retainedRunCount())
        var reclaimableTargets: [String: [URL]] = [:]
        for declaration in declarations {
            if declaration.storageClass == .runRecord {
                reclaimableTargets[declaration.id] = reclaimableRuns.map {
                    URL(fileURLWithPath: $0.directory.string)
                }
            } else if declaration.retentionPolicy.hasAutomaticPruneTargets {
                reclaimableTargets[declaration.id] = try pruneTargets(for: declaration)
            }
        }
        // Recorded rather than walked. Measuring 1.4 TiB to print a number is
        // a cost the question does not justify, and it is also the wrong
        // shape: most roots do not change in a given run, so most of that walk
        // re-derives what the previous one established. The explicit
        // measurement remains the way to check the record.
        let measurements: [String: StorageAllocationMeasurement]
        if measureAllocations {
            measurements = try await allocationMeasurements(
                declarations: declarations,
                reclaimableTargets: reclaimableTargets)
            allocationLedger.record(measurements.mapValues(\.allocatedBytes))
            allocationLedger.retaining(Set(declarations.map(\.id)))
        } else {
            measurements = allocationLedger.load().mapValues {
                StorageAllocationMeasurement(
                    allocatedBytes: $0.allocatedBytes,
                    // Reclaimable is a property of what a prune would select
                    // now, not of what a past measurement found, so it is left
                    // to the measurement that computes it.
                    reclaimableBytes: 0)
            }
        }
        let declaredWorkspaces = Dictionary(
            uniqueKeysWithValues: try persistentWorkspaceUsage().values.map {
                ($0.declaration.identity.directoryName, $0.declaration)
            })
        let workspaces = try workspaceDirectories().map { directory in
            let name = directory.lastComponent?.string ?? ""
            let declaration = declaredWorkspaces[name]
            return PersistentWorkspaceStatusRecord(
                name: name,
                identity: declaration?.identity,
                allocatedBytes: measureAllocations
                    ? try allocatedSize(URL(fileURLWithPath: directory.string)) : nil,
                retentionPolicy: declaration?.retentionPolicy,
                residency: declaration?.residency?.description,
                state: declaration?.retentionPolicy.isProtected == true
                    ? "protected"
                    : declaration != nil ? "retained" : "reclaimable")
        }
        var records = declarations.map { declaration in
            let exists = FileManager.default.fileExists(atPath: declaration.root.string)
            let measurement = measurements[declaration.id]
            let allocated = exists ? measurement?.allocatedBytes : 0
            let targets = reclaimableTargets[declaration.id] ?? []
            let reclaimable = targets.isEmpty ? 0 : measurement?.reclaimableBytes
            return StorageStatusRecord(
                id: declaration.id,
                owner: declaration.owner.rawValue,
                storageClass: declaration.storageClass,
                path: declaration.root.string,
                allocatedBytes: allocated,
                reclaimableBytes: reclaimable,
                retentionPolicy: declaration.retentionPolicy,
                residency: declaration.residency?.description,
                state: storageState(
                    declaration: declaration,
                    exists: exists,
                    hasReclaimableStorage: !targets.isEmpty))
        }
        records.sort { $0.id < $1.id }
        let report = StorageStatusReport(
            hostFilesystem: hostFilesystemStatus(),
            totals: storageTotals(
                storage: records,
                measuredDeclaredRoots: measureAllocations || !measurements.isEmpty,
                persistentWorkspaces: workspaces),
            storage: records,
            persistentWorkspaces: workspaces,
            unknownPaths: unknownOwnedPaths())
        try emit(report)
    }

    func prune(dryRun: Bool) async throws {
        try validateStorageDeclarations()
        let pruneLock: ColliderFileLock? =
            if dryRun {
                nil
            } else {
                try ColliderFileLock(
                    path: context.lockRoot.appending(
                        "cache-prune.lock"),
                    purpose: "Collider-owned storage pruning",
                    waitForExistingOwner: false)
            }
        defer { withExtendedLifetime(pruneLock) {} }
        let registry = RunRegistry(
            root: context.logRoot.appending("runs"))
        let reclaimableRuns = await registry.reclaimableRuns(
            keeping: retainedRunCount())
        let runBytes = try reclaimableRuns.reduce(into: UInt64(0)) { total, run in
            total &+= try allocatedSize(URL(fileURLWithPath: run.directory.string))
        }
        let pruneDeclarations =
            storageDeclarations
            .filter { $0.retentionPolicy.hasAutomaticPruneTargets }
            .sorted { $0.id < $1.id }
        let declaredWorkspaceNames = Set(
            catalog.components.flatMap(\.persistentWorkspaces).map(\.identity.directoryName))
        let orphanedWorkspaceNames = Set(
            try workspaceDirectories().compactMap(\.lastComponent?.string)
                .filter { !declaredWorkspaceNames.contains($0) })
        var targetRecords: [StorageRemovalTarget]
        var workspaceRecords: [PersistentWorkspaceRemovalTarget]
        var removalFailures: [StorageRemovalFailure] = []
        let availableBefore = hostFilesystemStatus()?.availableBytes

        if dryRun {
            targetRecords = try resolvedPruneTargets(pruneDeclarations).records
            workspaceRecords = try workspaceTargets(named: orphanedWorkspaceNames)
        } else {
            var locks = Set<TaskLock>()
            for declaration in pruneDeclarations {
                locks.formUnion(try catalog.workflowLocks(for: declaration))
            }
            (targetRecords, workspaceRecords, removalFailures) =
                try await context.runtime.withTaskLocks(
                    locks,
                    stateRoot: context.taskStateRoot,
                    purpose: "declared storage pruning"
                ) {
                    let resolved = try resolvedPruneTargets(pruneDeclarations)
                    // One target that will not go must not hold the rest of the
                    // store hostage. Every other target is collected, and what
                    // refused is carried to the end of the run and reported.
                    var failures: [StorageRemovalFailure] = []
                    for (declaration, urls) in resolved.targets {
                        for url in urls {
                            do {
                                try removeDeclaredTarget(url, from: declaration)
                            } catch let failure as StorageRemovalFailure {
                                failures.append(failure)
                            }
                        }
                    }
                    // An orphan belongs to no declared workspace, so no task
                    // takes a lock that names it.
                    let workspaces = try workspaceTargets(named: orphanedWorkspaceNames)
                    try removeWorkspaces(workspaces)
                    return (resolved.records, workspaces, failures)
                }
            try await registry.remove(reclaimableRuns)
        }
        // A target that refused was not reclaimed, so it does not belong in the
        // record of what this run recovered.
        let failedPaths = Set(removalFailures.map(\.target.string))
        targetRecords.removeAll { failedPaths.contains($0.path) }
        let declaredReclaimableBytes = targetRecords.reduce(UInt64(0)) {
            $0 &+ $1.allocatedBytes
        }
        let workspaceReclaimableBytes = workspaceRecords.reduce(UInt64(0)) {
            $0 &+ $1.allocatedBytes
        }

        // A prune is the other thing that changes a root, so it records what
        // it left behind. Only the roots it touched: measuring the rest would
        // be the walk this record exists to avoid.
        if !dryRun {
            let touched = Set(targetRecords.map(\.id))
            let changed = storageDeclarations.filter { touched.contains($0.id) }
            if !changed.isEmpty,
                let measured = try? await allocationMeasurements(
                    declarations: changed,
                    reclaimableTargets: [:])
            {
                allocationLedger.record(measured.mapValues(\.allocatedBytes))
            }
        }

        let selectedAllocatedBytes =
            runBytes &+ declaredReclaimableBytes &+ workspaceReclaimableBytes
        try emit(
            PruneResult(
                removedRuns: reclaimableRuns.map(\.id.rawValue),
                targets: targetRecords,
                persistentWorkspaces: workspaceRecords,
                selectedAllocatedBytes: selectedAllocatedBytes,
                recoveredBytes: dryRun ? nil : recoveredBytes(since: availableBefore),
                dryRun: dryRun))
        guard removalFailures.isEmpty else {
            throw StorageRemovalFailures(failures: removalFailures)
        }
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
        _ = try persistentWorkspaceUsage()
    }

    private func retainedRunCount() -> Int {
        for declaration in storageDeclarations where declaration.storageClass == .runRecord {
            if case .boundedHistory(let maximumEntries) = declaration.retentionPolicy {
                return Int(maximumEntries)
            }
        }
        return 0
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

    private func persistentWorkspaceUsage() throws -> [PersistentWorkspaceIdentity:
        PersistentWorkspaceUsage]
    {
        var usage: [PersistentWorkspaceIdentity: PersistentWorkspaceUsage] = [:]
        for component in catalog.components {
            for workspace in component.persistentWorkspaces {
                if var existing = usage[workspace.identity] {
                    guard existing.declaration == workspace else {
                        throw WorkspaceFailure.message(
                            "persistent workspace '\(workspaceLabel(workspace.identity))' has conflicting declarations"
                        )
                    }
                    existing.consumers.insert(component.descriptor.id)
                    usage[workspace.identity] = existing
                } else {
                    usage[workspace.identity] = PersistentWorkspaceUsage(
                        declaration: workspace,
                        consumers: [component.descriptor.id])
                }
            }
        }
        return usage
    }

    /// Bring every identity-context root within its declared count.
    ///
    /// A context costs gigabytes and every identity-changing edit mints
    /// another, so a root left to an explicit prune grows for as long as nobody
    /// runs one. This is that bound, applied where planning has already
    /// resolved both halves of the answer: which contexts a current identity
    /// reaches, and how many of the rest a declaration keeps.
    ///
    /// Reachability outranks the count. A context a planned task will read is
    /// never a candidate however old it is, so the bound only ever applies to
    /// contexts nothing in this run can reach.
    ///
    /// A refusal here is not a build failure. The context stays, the run
    /// proceeds, and an explicit prune is where a caller asks to be told.
    func boundIdentityContexts() throws {
        for declaration in storageDeclarations {
            guard
                case .taskIdentityContexts(let location, let retaining) =
                    declaration.retentionPolicy
            else { continue }
            let unreachable = try obsoleteTaskIdentityContexts(
                in: declaration, at: location)
            guard unreachable.count > Int(retaining) else { continue }
            for url in unreachable.sorted(by: newestFirst).dropFirst(Int(retaining)) {
                try? removeDeclaredTarget(url, from: declaration)
            }
        }
    }

    private func pruneTargets(
        for declaration: StorageDeclaration
    ) throws -> [URL] {
        // An explicit prune collects every unreachable context. The retained
        // count bounds what a run leaves behind, not what an operator asking
        // for collection gets.
        if case .taskIdentityContexts(let location, _) = declaration.retentionPolicy {
            return try obsoleteTaskIdentityContexts(in: declaration, at: location)
        }
        if case .boundedHistory(let maximumEntries) = declaration.retentionPolicy {
            guard declaration.storageClass != .runRecord else { return [] }
            return try obsoleteHistoryEntries(
                in: declaration,
                keeping: Int(maximumEntries))
        }
        guard declaration.storageClass == .generation,
            let activeLink = declaration.activeGenerationLink
        else {
            throw StorageCatalogFailure.invalid(
                "explicit prune requires generation storage with active-link retention: "
                    + declaration.id)
        }
        guard case .keepActiveAndRollback(let rollbackCount) = declaration.retentionPolicy else {
            throw StorageCatalogFailure.invalid(
                "generation pruning requires generation retention: \(declaration.id)")
        }
        guard let generationNaming = declaration.generationNaming else {
            throw StorageCatalogFailure.invalid(
                "generation pruning requires a naming contract: \(declaration.id)")
        }
        let root = URL(fileURLWithPath: declaration.root.string, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let activeName = try activeGenerationName(link: activeLink)
        let entries = try realDirectories(in: root)
        let generations = try matching(entries, pattern: generationNaming)
            .filter { $0.lastPathComponent != activeName }
            .sorted(by: newestFirst)
        var targets = Array(generations.dropFirst(Int(rollbackCount)))
        if let naming = declaration.interruptedCandidateNaming {
            targets += try matching(entries, pattern: naming)
        }
        return targets.sorted { $0.path < $1.path }
    }

    private func obsoleteHistoryEntries(
        in declaration: StorageDeclaration,
        keeping retainedEntryCount: Int
    ) throws -> [URL] {
        let root = URL(fileURLWithPath: declaration.root.string, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let entries = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [
                .isSymbolicLinkKey, .contentModificationDateKey,
            ]
        )
        .filter { url in
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            return values?.isSymbolicLink != true
        }
        .sorted(by: newestFirst)
        return Array(entries.dropFirst(retainedEntryCount))
            .sorted { $0.path < $1.path }
    }

    private func obsoleteTaskIdentityContexts(
        in declaration: StorageDeclaration,
        at location: ContextLocation
    ) throws -> [URL] {
        let root = resolvedFilesystemPath(declaration.root)
        let rootURL = URL(fileURLWithPath: root.string, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.string) else { return [] }

        let active = Set(
            catalog.tasks.flatMap { task in
                (task.swiftProducts.map(\.invocation) + task.swiftTests.map(\.invocation))
                    .map { resolvedFilesystemPath($0.scratchPath) }
                    .filter { $0.isContained(in: root) }
            })
        var enclosing = [rootURL]
        for _ in 0..<location.intermediateLevels {
            enclosing = try enclosing.flatMap { try realDirectories(in: $0) }
        }
        let candidates = try enclosing.flatMap {
            try matching(realDirectories(in: $0), pattern: location.naming)
        }
        if candidates.isEmpty {
            try requireNoContextsOutside(location, under: rootURL, of: declaration)
        }
        return candidates.filter {
            !active.contains(resolvedFilesystemPath(FilePath($0.path)))
        }.sorted { $0.path < $1.path }
    }

    /// A declaration whose contexts sit at a depth it does not name collects
    /// nothing and says so as though the root were clean, which is how one such
    /// root reached 156 GiB. An empty result is only trustworthy when the root
    /// really holds no contexts, so prove that before returning it.
    private func requireNoContextsOutside(
        _ location: ContextLocation,
        under rootURL: URL,
        of declaration: StorageDeclaration
    ) throws {
        var frontier = [rootURL]
        var depth: UInt32 = 0
        while !frontier.isEmpty, depth <= location.intermediateLevels + 2 {
            let found = try frontier.flatMap {
                try matching(realDirectories(in: $0), pattern: location.naming)
            }
            if let example = found.first, depth != location.intermediateLevels {
                throw StorageCatalogFailure.invalid(
                    "\(declaration.id) declares its contexts beneath "
                        + "\(location.intermediateLevels) intermediate level(s) of "
                        + "\(declaration.root), but one sits beneath \(depth): "
                        + example.path)
            }
            frontier = try frontier.flatMap { try realDirectories(in: $0) }
            depth += 1
        }
    }

    private func resolvedPruneTargets(
        _ declarations: [StorageDeclaration]
    ) throws -> (
        targets: [(StorageDeclaration, [URL])],
        records: [StorageRemovalTarget]
    ) {
        var targets: [(StorageDeclaration, [URL])] = []
        var records: [StorageRemovalTarget] = []
        for declaration in declarations {
            let urls = try pruneTargets(for: declaration)
            targets.append((declaration, urls))
            for url in urls {
                records.append(
                    StorageRemovalTarget(
                        id: declaration.id,
                        path: url.path,
                        allocatedBytes: try allocatedSize(url)))
            }
        }
        records.sort { $0.path < $1.path }
        return (targets, records)
    }

    private func activeGenerationName(link: FilePath) throws -> String? {
        let linkURL = URL(fileURLWithPath: link.string)
        guard let values = try? linkURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
            values.isSymbolicLink == true
        else { return nil }
        let destination = try FileManager.default.destinationOfSymbolicLink(
            atPath: link.string)
        return URL(
            fileURLWithPath: destination,
            relativeTo: linkURL.deletingLastPathComponent()
        ).standardizedFileURL.lastPathComponent
    }

    private func realDirectories(in root: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [
                .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
            ]
        ).filter { url in
            guard
                let values = try? url.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    private func matching(
        _ entries: [URL],
        pattern: DirectoryNamePattern
    ) throws -> [URL] {
        let expression = try NSRegularExpression(pattern: pattern.rawValue)
        return entries.filter { url in
            let name = url.lastPathComponent
            return expression.firstMatch(
                in: name,
                range: NSRange(name.startIndex..., in: name)) != nil
        }
    }

    private func newestFirst(_ left: URL, _ right: URL) -> Bool {
        let leftDate = try? left.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        let rightDate = try? right.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        if leftDate == rightDate { return left.path < right.path }
        return (leftDate ?? .distantPast) > (rightDate ?? .distantPast)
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

    private func removeDeclaredTarget(
        _ target: URL,
        from declaration: StorageDeclaration
    ) throws {
        let root = resolvedFilesystemPath(declaration.root)
        let path = resolvedFilesystemPath(FilePath(target.path))
        guard path != root, path.isContained(in: root) else {
            throw StorageCatalogFailure.invalid(
                "refusing to prune outside declared storage: \(declaration.id), \(path)")
        }
        do {
            try FileManager.default.removeItem(atPath: path.string)
        } catch {
            // The fast path failed. Descend to learn which entry refuses and
            // why, and take the tree down as far as it will go on the way.
            let offending = firstUnremovableDescendant(of: path)
            if offending == nil,
                (try? FileManager.default.removeItem(atPath: path.string)) != nil
            {
                return
            }
            throw StorageRemovalFailure(
                declaration: declaration.id,
                target: path,
                offendingPath: offending?.path ?? path,
                underlying: offending?.error ?? error)
        }
    }

    /// The path a removal actually refused, found by removing the tree entry by
    /// entry rather than by predicting which entry would refuse.
    ///
    /// `FileManager` reports the item the caller named, so a tree of thousands
    /// of entries yields one error naming its root and nothing about which
    /// descendant refused. Inspecting modes to guess the culprit answers a
    /// different question than the kernel does -- it found nothing on a tree
    /// that reliably refuses -- so this descends and reports the entry whose
    /// own removal failed, with the error that removal returned.
    ///
    /// Deepest first, so a directory is only reached once its contents are
    /// gone. Entries removed before the failure stay removed: the whole tree
    /// was already selected for collection.
    private func firstUnremovableDescendant(
        of path: FilePath
    ) -> (path: FilePath, error: any Error)? {
        let manager = FileManager.default
        guard
            let walker = manager.enumerator(
                at: URL(fileURLWithPath: path.string),
                includingPropertiesForKeys: nil)
        else { return nil }
        let entries = (walker.allObjects.compactMap { $0 as? URL })
            .sorted { $0.pathComponents.count > $1.pathComponents.count }
        var first: (path: FilePath, error: any Error)?
        var refused = 0
        for entry in entries {
            do {
                try manager.removeItem(at: entry)
            } catch {
                // Keep going. Stopping at the first refusal leaves everything
                // that would have gone, and reports one path when the useful
                // fact is how many refuse and whether they share a shape.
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
        // Every descendant went; the target itself is what refuses.
        return first
    }

    private func resolvedFilesystemPath(_ path: FilePath) -> FilePath {
        FilePath(
            URL(fileURLWithPath: path.string)
                .resolvingSymlinksInPath().path
        ).lexicallyNormalized()
    }

    /// Where the measured allocation of each declared root is kept.
    var allocationLedger: StorageAllocationLedger {
        StorageAllocationLedger(root: context.stateRoot)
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

    /// Where the Linux sandbox keeps persistent workspaces: one directory per
    /// workspace identity, named by `PersistentWorkspaceIdentity.directoryName`.
    private var workspaceRoot: FilePath { context.cacheRoot.appending("workspaces") }

    private func workspaceDirectories() throws -> [FilePath] {
        guard FileManager.default.fileExists(atPath: workspaceRoot.string) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: workspaceRoot.string)
            .sorted()
            .map { workspaceRoot.appending($0) }
            .filter {
                (try? URL(fileURLWithPath: $0.string)
                    .resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
    }

    private func workspaceTargets(
        named names: Set<String>
    ) throws -> [PersistentWorkspaceRemovalTarget] {
        try workspaceDirectories()
            .filter { names.contains($0.lastComponent?.string ?? "") }
            .map {
                PersistentWorkspaceRemovalTarget(
                    name: $0.lastComponent?.string ?? "",
                    path: $0.string,
                    allocatedBytes: try allocatedSize(URL(fileURLWithPath: $0.string)))
            }
    }

    private func removeWorkspaces(_ workspaces: [PersistentWorkspaceRemovalTarget]) throws {
        for workspace in workspaces {
            let path = FilePath(workspace.path)
            guard path.removingLastComponent() == workspaceRoot else {
                throw WorkspaceFailure.message(
                    "persistent workspace is outside the workspace root: \(workspace.path)")
            }
            try FileManager.default.removeItem(atPath: workspace.path)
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

private func workspaceLabel(_ identity: PersistentWorkspaceIdentity) -> String {
    guard let target = identity.artifactTarget else {
        return "\(identity.key):any:\(identity.role)"
    }
    let abi = target.abi.map { "-\($0)" } ?? ""
    let api = target.androidAPILevel.map { "-api\($0)" } ?? ""
    return
        "\(identity.key):\(target.operatingSystem.rawValue)-\(target.architecture.rawValue)\(abi)\(api):\(identity.role)"
}

private func allocatedSize(of roots: [URL]) throws -> UInt64 {
    try roots.reduce(into: UInt64(0)) { total, root in
        total &+= try allocatedSize(root)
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
