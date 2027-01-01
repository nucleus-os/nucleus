import Foundation  // FileHandle.standardError reports benchmark failures.
import BenchmarkSupport
import LinuxAccessibility
import LinuxReactor
import NucleusUI

@main
struct NucleusLinuxBenchmarks {
    @MainActor
    static func main() {
        LinuxMainRunLoop.run {
            do {
                try await BenchmarkProgram.run(
                    workloads: [
                        atSPIProjectionWorkload(nodeCount: 10_000),
                        retainedAccessibility(120),
                        retainedAccessibility(1_920),
                        reactorWakeCoalescingWorkload(wakeCount: 10_000),
                        reactorReadinessBacklogWorkload(
                            descriptorCount: 256,
                            completionBudget: 32),
                        reactorCancellationChurnWorkload(replacementCount: 4_096),
                    ],
                    arguments: Array(CommandLine.arguments.dropFirst()),
                    productName: "NucleusLinuxBenchmarks")
                return 0
            } catch {
                FileHandle.standardError.write(
                    Data("benchmark error: \(error)\n".utf8))
                return 1
            }
        }
    }
}

/// Retain the same window throughout. Each phase measures a single publication
/// or projection. No bus, renderer, layout pass or assistive client runs here.
@MainActor
private func retainedAccessibility(_ count: Int) -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "host-projection", name: "retained-accessibility-\(count)",
        inputSize: UInt64(count), seed: 0x4158_5452_4545, minimumIterations: 21,
        budgets: [
            .exact("initial_nodes", UInt64(count + 2)),
            .exact("clean_projected", 0),
            .exact("clean_copied", 0),
            .exact("clean_compared", 0),
            .exact("clean_sorted", 0),
            .exact("clean_merged", 0),
            .exact("announcement_copied", 0),
            .exact("one_projected", 1),
            .exact("one_visited", 2),
            .exact("one_compared", 1),
            .exact("one_copied", 1),
            .exact("batch_copied", UInt64((count + 15) / 16)),
            .exact("batch_projected", UInt64((count + 15) / 16)),
            .exact("announcement_projected", 0),
            .exact("announcement_events", 1),
            .exact("moved_projected", UInt64(count + 1)),
        ],
        body: {
            var phases = BenchmarkPhaseRecorder()
            let scene = WindowScene(inMemoryWindows: [])
            let (root, labels) = phases.measure("construct") {
                scene.uiContext.construct {
                    let root = View()
                    let window = Window(title: "Table", frame: Rect(width: 1920, height: 1440))
                    let labels = (0..<count).map { i in
                        let label = Label("Item \(i)")
                        label.frame = Rect(
                            x: Double(i % 32 * 60), y: Double(i / 32 * 24), width: 60, height: 24)
                        root.addSubview(label)
                        return label
                    }
                    let id = scene.uiContext.allocateAccessibilityID()
                    root.accessibilityVirtualChildrenProvider = {
                        [
                            AccessibilityVirtualElement(
                                id: id,
                                properties: .init(
                                    isElement: true, label: "Total", role: .staticText),
                                frame: Rect(width: 60, height: 24))
                        ]
                    }
                    window.setContentView(root)
                    window.orderFront()
                    scene.addWindow(window)
                    return (root, labels)
                }
            }
            let tree = scene.accessibilityTree
            var model = AtSPIExportModel(applicationName: "Table")
            var metrics: [String: UInt64] = [:]
            var checksum: UInt64 = 0
            var reader = AccessibilityTreeSnapshot()
            @MainActor func publish(_ phase: String) -> AccessibilityTreeUpdate {
                let change = phases.measure(phase + "_tree") { tree.publish() }
                // Keep the prior value alive across the edit, as an off-thread
                // reader can. Charge materialization and release separately.
                phases.measure(phase + "_snapshot") { reader = tree.snapshot }
                let projection = phases.measure(phase + "_projection") {
                    model.project(snapshot: reader, update: change)
                }
                metrics[phase + "_visited"] = tree.lastMetrics.nodesVisited
                metrics[phase + "_reused"] = tree.lastMetrics.cachedSubtreesReused
                metrics[phase + "_merged"] = tree.lastMetrics.entriesMerged
                metrics[phase + "_compared"] = tree.lastMetrics.nodesCompared
                metrics[phase + "_sorted"] = tree.lastMetrics.idsSorted
                metrics[phase + "_copied"] = tree.lastMetrics.nodesCopied
                metrics[phase + "_projected"] = projection.objectsProjected
                metrics[phase + "_events"] = projection.emittedEvents
                checksum.mix(projection.exportedObjects)
                checksum.mix(projection.emittedEvents)
                checksum.mix(change.revision)
                return change
            }
            metrics["initial_nodes"] = UInt64(publish("initial").inserted.count)
            guard publish("clean").isEmpty else {
                throw BenchmarkFailure.semantic("clean semantic tree changed")
            }
            let edited = labels[count / 2]
            phases.measure("one_mutation") { edited.text = "Changed" }
            let edit = publish("one")
            guard edit.updated.map(\.id) == [edited.accessibilityID],
                edit.updated.first?.label == "Changed"
            else { throw BenchmarkFailure.semantic("wrong semantic edit") }
            phases.measure("batch_mutation") {
                for i in stride(from: 0, to: count, by: 16) { labels[i].text = "Batch" }
            }
            _ = publish("batch")
            edited.postAccessibilityAnnouncement("Ready")
            let announcement = publish("announcement")
            guard announcement.updated.isEmpty,
                announcement.notifications.first?.announcement == "Ready"
            else { throw BenchmarkFailure.semantic("lost standalone announcement") }
            root.frame.x += 1
            _ = publish("moved")
            try phases.measure("disconnect") { try scene.disconnect() }
            return BenchmarkSample(
                metrics: metrics, semanticChecksum: checksum,
                phaseNanoseconds: phases.phaseNanoseconds)
        })
}

@MainActor
private func atSPIProjectionWorkload(
    nodeCount: Int
) -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "host-projection",
        name: "at-spi-initial-clean-one-node-\(nodeCount)",
        inputSize: UInt64(nodeCount),
        seed: 0x4154_5350_4932_0001,
        budgets: [
            .exact("initial_objects_projected", UInt64(nodeCount + 1)),
            .exact("initial_exported_objects", UInt64(nodeCount + 1)),
            .exact("initial_added_paths", UInt64(nodeCount + 1)),
            .exact("clean_objects_projected", 0),
            .exact("clean_events", 0),
            .exact("incremental_objects_projected", 1),
            .exact("incremental_objects_reused", UInt64(nodeCount)),
            .exact("incremental_events", 1),
            .exact("incremental_added_paths", 0),
            .exact("incremental_removed_paths", 0),
        ],
        body: {
            precondition(nodeCount >= 3)
            var phases = BenchmarkPhaseRecorder()
            var initialSnapshot = AccessibilityTreeSnapshot()
            var initialUpdate = AccessibilityTreeUpdate(
                revision: 0,
                rootIDs: [],
                inserted: [],
                updated: [],
                removed: [],
                notifications: [])
            let targetID = AccessibilityID(
                context: 1,
                ordinal: UInt64(nodeCount))
            var copiedBytes: UInt64 = 0

            phases.measure("setup") {
                let windowID = AccessibilityID(context: 1, ordinal: 1)
                let listID = AccessibilityID(context: 1, ordinal: 2)
                let itemIDs = (3...nodeCount).map {
                    AccessibilityID(context: 1, ordinal: UInt64($0))
                }
                var nodes: [AccessibilityID: AccessibilityNodeSnapshot] = [:]
                nodes.reserveCapacity(nodeCount)
                nodes[windowID] = benchmarkAccessibilityNode(
                    id: windowID,
                    parentID: nil,
                    childIDs: [listID],
                    role: .window,
                    label: "Benchmark")
                nodes[listID] = benchmarkAccessibilityNode(
                    id: listID,
                    parentID: windowID,
                    childIDs: itemIDs,
                    role: .list,
                    label: "Items")
                for (index, id) in itemIDs.enumerated() {
                    let label = "item-\(index)"
                    copiedBytes += UInt64(label.utf8.count)
                    nodes[id] = benchmarkAccessibilityNode(
                        id: id,
                        parentID: listID,
                        childIDs: [],
                        role: .listItem,
                        label: label)
                }
                initialSnapshot = AccessibilityTreeSnapshot(
                    revision: 1,
                    rootIDs: [windowID],
                    nodes: nodes)
                initialUpdate = AccessibilityTreeUpdate(
                    revision: 1,
                    rootIDs: [windowID],
                    inserted: nodes.values.sorted { $0.id < $1.id },
                    updated: [],
                    removed: [],
                    notifications: [])
            }

            var model: AtSPIExportModel? = AtSPIExportModel(
                applicationName: "NucleusBenchmark")
            let initial = phases.measure("initial_projection") {
                model!.project(
                    snapshot: initialSnapshot,
                    update: initialUpdate)
            }
            let clean = phases.measure("clean_projection") {
                model!.project(
                    snapshot: initialSnapshot,
                    update: AccessibilityTreeUpdate(
                        revision: 1,
                        rootIDs: initialSnapshot.rootIDs,
                        inserted: [],
                        updated: [],
                        removed: [],
                        notifications: []))
            }

            var revisedSnapshot = initialSnapshot
            var revisedNode = revisedSnapshot.nodes[targetID]!
            revisedNode.label = "changed-item"
            revisedSnapshot.revision = 2
            revisedSnapshot.nodes[targetID] = revisedNode
            copiedBytes += UInt64("changed-item".utf8.count)
            let incremental = phases.measure("incremental_projection") {
                model!.project(
                    snapshot: revisedSnapshot,
                    update: AccessibilityTreeUpdate(
                        revision: 2,
                        rootIDs: revisedSnapshot.rootIDs,
                        inserted: [],
                        updated: [revisedNode],
                        removed: [],
                        notifications: []))
            }
            phases.measure("teardown") {
                model = nil
            }

            var checksum = initial.exportedObjects
            checksum.mix(initial.emittedEvents)
            checksum.mix(clean.objectsReused)
            checksum.mix(incremental.emittedEvents)
            return BenchmarkSample(
                metrics: [
                    "initial_objects_projected": initial.objectsProjected,
                    "initial_exported_objects": initial.exportedObjects,
                    "initial_added_paths": initial.addedPaths,
                    "initial_events": initial.emittedEvents,
                    "clean_objects_projected": clean.objectsProjected,
                    "clean_objects_reused": clean.objectsReused,
                    "clean_events": clean.emittedEvents,
                    "incremental_objects_projected":
                        incremental.objectsProjected,
                    "incremental_objects_reused": incremental.objectsReused,
                    "incremental_events": incremental.emittedEvents,
                    "incremental_added_paths": incremental.addedPaths,
                    "incremental_removed_paths": incremental.removedPaths,
                    "copied_bytes": copiedBytes,
                ],
                semanticChecksum: checksum,
                phaseNanoseconds: phases.phaseNanoseconds)
        })
}

private func benchmarkAccessibilityNode(
    id: AccessibilityID,
    parentID: AccessibilityID?,
    childIDs: [AccessibilityID],
    role: AccessibilityRole,
    label: String
) -> AccessibilityNodeSnapshot {
    AccessibilityNodeSnapshot(
        id: id,
        parentID: parentID,
        childIDs: childIDs,
        windowID: WindowID(rawValue: 1),
        role: role,
        label: label,
        description: nil,
        value: nil,
        state: [.enabled, .visible],
        actions: [],
        orientation: nil,
        rangeValue: nil,
        textSelection: nil,
        relationships: [:],
        frameInScene: .zero,
        liveRegion: .off)
}
