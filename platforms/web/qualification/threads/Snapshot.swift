import NucleusGraphics
import NucleusSynchronization
import RenderModel
import Synchronization

private func check(_ valid: Bool, line: Int = #line) {
    if !valid {
        print("Snapshot invariant failed at line", line)
        fatalError("snapshot invariant")
    }
}

private let lock = Lock(0)

@c(countedVisit)
func countedVisit() {
    lock.withLock { $0 += 1 }
}

@c(totalVisits)
func totalVisits() -> Int32 {
    Int32(lock.withLockIfAvailable { $0 } ?? -1)
}

@c(holdLock)
func holdLock(_ barrier: @convention(c) () -> Void) {
    lock.withLock { _ in barrier() }
}

private let wakes = Atomic<Int32>(0)
private let released = Atomic<Int32>(0)

// One retained pointer crosses pthread_create. Only the consuming worker
// may drop that retain, including on cancellation.
private final class Reader: Sendable {
    let snapshot: RenderSnapshot
    let count: Int
    let paint: PaintContentHandle
    let image: UInt64
    let damage: DamageState?

    @MainActor init(_ snapshot: RenderSnapshot, from publisher: Publisher) {
        self.snapshot = snapshot
        count = publisher.count
        paint = publisher.paint
        image = publisher.image
        damage = snapshot.damage[2]
    }

    deinit { released.wrappingAdd(1, ordering: .relaxed) }
}

@c(inspectReader)
func inspectReader(_ pointer: UnsafeMutableRawPointer, _ latest: Bool) -> Bool {
    let reader = Unmanaged<Reader>.fromOpaque(pointer).takeUnretainedValue()
    let snapshot = reader.snapshot
    guard let children = snapshot.tree.get(1)?.children,
        children.count == reader.count - 1,
        snapshot.damage[2] == reader.damage,
        snapshot.tree.get(3)?.presentedContent() == .paint(reader.paint),
        snapshot.lease?.images[reader.image] == (latest ? replacement : original)
    else { return false }
    for (index, child) in children.enumerated() where child != UInt64(index + 2) {
        return false
    }
    return snapshot.revision == (latest ? 514 : 1)
        && snapshot.tree.layers.count == reader.count
        && snapshot.tree.get(2)?.effectiveOpacity() == (latest ? 0.375 : 1)
        && snapshot.tree.get(UInt64(reader.count)) != nil
}

@c(dropReader)
func dropReader(_ pointer: UnsafeMutableRawPointer) {
    Unmanaged<Reader>.fromOpaque(pointer).release()
}

private let original = ImageSource(content: .encoded(bytes: [1, 2, 3]))
private let replacement = ImageSource(content: .encoded(bytes: [4, 5, 6]))

// Only document callbacks touch the publisher. No Swift job is implicitly
// scheduled on the browser event loop by a pthread.
@MainActor
private final class Publisher {
    let count: Int
    let store = RetainedTreeStore(
        resourceHost: SwiftResourceHost(),
        limits: SnapshotLimits(revisions: 3))
    var first: RenderSnapshot?
    var current: RenderSnapshot?
    var extra: RenderSnapshot?
    var edits = 0
    var peak: UInt64 = 0
    let baseline: SnapshotUsage
    let paint: PaintContentHandle
    let image: UInt64

    init(_ count: Int) {
        self.count = count
        image = store.resourceHost.images.register(original)
        paint = store.resourceHost.paintContents.register(
            [PaintCommand(kind: .image, w: 4, h: 4, imageHandle: image)], width: 4, height: 4)
        var tx = Transaction(contextId: compositorContextId)
        for id in UInt64(1)...UInt64(count) {
            tx.created.append(
                LayerCreated(
                    nodeId: id, kind: .container,
                    initialContent: id == 3 ? .paint(paint) : .none))
            tx.inserted.append(LayerInserted(nodeId: id, parentId: id == 1 ? 0 : 1, index: .max))
        }
        try! store.ingest(tx).get()
        first = store.publish()!
        baseline = store.snapshotUsage
        store.publicationWake = { wakes.wrappingAdd(1, ordering: .releasing) }
    }

    func edit(_ opacity: Float, content: ContentDelta = .unchanged) {
        var tx = Transaction(contextId: compositorContextId)
        var value = LayerPropertyUpdate(nodeId: 2)
        value.opacity = opacity
        value.content = content
        tx.propertyUpdates = [value]
        try! store.ingest(tx).get()
    }
}

@MainActor private var publisher: Publisher?
@MainActor private var retiring: RetainedTreeStore?
@MainActor private var measurements: [Int32] = []

@MainActor @c(readMeasurement)
func readMeasurement(_ index: Int32) -> Int32 {
    guard measurements.indices.contains(Int(index)) else { return -1 }
    return measurements[Int(index)]
}

@MainActor @c(beginScene)
func beginScene(_ count: Int32) -> UnsafeMutableRawPointer {
    check(publisher == nil && retiring == nil)
    wakes.store(0, ordering: .relaxed)
    released.store(0, ordering: .relaxed)
    let p = Publisher(Int(count))
    publisher = p
    return Unmanaged.passRetained(Reader(p.first!, from: p)).toOpaque()
}

@MainActor @c(editScene)
func editScene() -> Int32 {
    let p = publisher!
    for _ in 0..<32 {
        p.edit(p.edits.isMultiple(of: 2) ? 0.25 : 0.75)
        let next = p.store.publish()!
        check(next.changed == [2] && next.baseRevision == UInt64(p.edits + 1))
        p.peak = max(p.peak, p.store.snapshotUsage.bytes - p.baseline.bytes)
        p.current = next
        p.edits += 1
    }
    guard p.edits == 512 else { return 0 }
    let detached = p.current!.tree.layers.detachedStorage(from: p.first!.tree.layers)!
    check(detached.records == 15 && detached.pages <= 16)
    check(
        p.store.snapshotUsage.allocations - p.baseline.allocations == Int(detached.pages) * p.edits)
    measurements.append(contentsOf: [
        Int32(p.baseline.bytes), Int32(p.peak), Int32(detached.pages), Int32(detached.bytes),
    ])
    p.extra = p.store.publish()!
    p.first = nil
    check(p.store.resourceHost.images.replace(p.image, with: replacement))
    // Property-only deltas travel in changed. Include a content change
    // to exercise the independent damage ledger under backpressure.
    p.edit(0.375, content: .paint(p.paint))
    check(p.store.publish() == nil && p.store.snapshotUsage.revisions == 3)
    return 1
}

@MainActor @c(resumeScene)
func resumeScene() -> UnsafeMutableRawPointer? {
    // The wake runs after the inbox lock is released. Never probe that
    // lock from the document while the final worker release is pending.
    guard wakes.load(ordering: .acquiring) != 0 else { return nil }
    let p = publisher!
    check(wakes.load(ordering: .acquiring) == 1 && released.load(ordering: .relaxed) == 1)
    let next = p.store.publish()!
    check(next.baseRevision == 513 && next.changed == [2])
    check(next.damage[2]?.flags.content == true && next.damage[2]?.flags.property == true)
    p.store.resourceHost.images.release(p.image)
    p.store.resourceHost.paintContents.release(p.paint)
    p.current = nil
    p.extra = nil
    p.store.publicationWake = nil
    retiring = p.store
    publisher = nil
    return Unmanaged.passRetained(Reader(next, from: p)).toOpaque()
}

@MainActor @c(drainScene)
func drainScene() -> Int32 {
    let store = retiring!
    let steps = store.reclaimSnapshots()
    check(steps <= 128)
    if store.snapshotUsage.pending != 0 { return 0 }
    check(store.snapshotUsage.revisions == 0 && store.snapshotUsage.bytes == 0)
    check(store.resourceHost.paintContents.count == 0)
    check(released.load(ordering: .acquiring) == 2 && wakes.load(ordering: .acquiring) == 1)
    retiring = nil
    return 1
}
