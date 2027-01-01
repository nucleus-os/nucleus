internal import BitmeadowSynchronization

/// Charge retained buffers by capacity. Counts exclude allocator headers,
/// hash-table slack, backend paragraph caches and GPU allocations.
package struct SnapshotUsage: Sendable, Equatable {
    package fileprivate(set) var revisions = 0
    package fileprivate(set) var pages = 0
    package fileprivate(set) var allocations = 0
    package fileprivate(set) var bytes: UInt64 = 0
    package fileprivate(set) var restorationBytes: UInt64 = 0
    package fileprivate(set) var pending = 0
}

package struct SnapshotLimits: Sendable {
    /// The revisions that may live while one reader takes frames. Each further
    /// reader adds one.
    let revisions: Int
    let bytes: UInt64
    let batch: Int

    package init(revisions: Int = 4, bytes: UInt64 = 256 << 20, batch: Int = 128) {
        precondition(revisions > 0 && bytes > 0 && batch > 0)
        self.revisions = revisions
        self.bytes = bytes
        self.batch = batch
    }
}

/// The last reader can disappear on any executor. Return work to the
/// publishing owner without destroying a tree of buffers on that reader.
final class SnapshotReturns: Sendable {
    struct State {
        var roots: [SnapshotStorage.Root] = []
        var wake: (@Sendable () -> Void)?
    }
    let state = Lock(State())
}

package final class SnapshotLease: Sendable {
    private let retire: @Sendable () -> Void
    package let images: [UInt64: ImageSource]
    private let registry: ObjectIdentifier
    /// A contiguous pass over the drained journal. Only an isolated paint
    /// replacement supplies the preceding handle. A general write clears it.
    package struct Change: Sendable {
        package let id: UInt64
        package let previous: PaintContentHandle
        package let paint: PaintContentHandle
        package let registration: PaintContentStore.Registration?
    }
    private let changes: [Change]

    fileprivate init(
        images: [UInt64: ImageSource], registry: PaintContentStore,
        changes: [Change],
        retire: @escaping @Sendable () -> Void
    ) {
        self.images = images
        self.registry = ObjectIdentifier(registry)
        self.changes = changes
        self.retire = retire
    }

    package func edits(in store: PaintContentStore) -> [Change]? {
        registry == ObjectIdentifier(store) ? changes : nil
    }

    deinit { retire() }
}

/// A retained page owns one reference to each child. New revisions visit
/// shared pages once at the frontier and never enumerate their descendants.
@MainActor
final class SnapshotStorage {
    enum Key: Hashable, Sendable {
        case buffer(UInt)
        case bindings(UInt64, UInt)
        case paint(PaintContentHandle)
        case texture(SnapshotHandle)
        case effect(UInt64)
        case images(UInt64)
    }

    typealias Links = [Entry]

    struct Root: Sendable {
        var links: Links = []
        // Return the delta with the root. The final reader can hand off
        // even a cold scene without dropping every registration itself.
        var changes: [SnapshotLease.Change] = []
        var bytes: UInt64 = 0
    }

    /// A key finds a shared resource on capture. A direct edge to that
    /// entry lets retirement count down without looking it up again.
    @MainActor final class Entry {
        let key: Key
        var value: (any Sendable)?
        let bytes: UInt64
        let page: Bool
        let restoration: Bool
        var children: Links = []
        var references = 0

        init(_ key: Key, _ value: any Sendable, bytes: UInt64, page: Bool, restoration: Bool) {
            self.key = key
            self.value = value
            self.bytes = bytes
            self.page = page
            self.restoration = restoration
        }
    }

    private let returns = SnapshotReturns()
    private let limits: SnapshotLimits
    private let host: SwiftResourceHost
    private var entries: [Key: Entry] = [:]
    // One live supplier per occupied leaf prefix. This index grants no
    // references. Dropping its page removes the hint, in any reader order.
    private var leaves: [UInt64: Entry] = [:]
    // Enqueue whole lists in constant time, even for image catalogs with
    // many members. Each step visits just one incoming edge.
    private var pending: [Links] = []
    /// The references taken since the last publication was admitted.
    private var captured = 0
    private var imageUses: [UInt64: Int] = [:]
    private var imagesByLayer: [UInt64: [UInt64]] = [:]
    private var imageGeneration: UInt64?
    private var catalog: UInt64 = 0
    private(set) var usage = SnapshotUsage()
    var wake: (@Sendable () -> Void)?
    /// See `RetainedTreeStore.readers`.
    var readers = 1

    init(host: SwiftResourceHost, limits: SnapshotLimits) {
        self.host = host
        self.limits = limits
    }

    /// Whether there is room for another revision. What retired ones still have
    /// to let go of counts by its bytes and holds nothing else back. Letting go
    /// of twice what the last publication took keeps that from ever growing
    /// for long, at a cost in proportion to the publication's own.
    ///
    /// Arm the wake under the same lock as returns so a racing last drop
    /// cannot leave the newest unpublished state asleep.
    func admit() -> Bool {
        reclaim(atMost: max(limits.batch, 2 * captured))
        captured = 0
        guard usage.revisions < limits.revisions + max(readers, 1) - 1, usage.bytes < limits.bytes
        else {
            let ready = returns.state.withLock { state in
                if !state.roots.isEmpty || !pending.isEmpty { return true }
                state.wake = wake
                return false
            }
            if ready { wake?() }
            return false
        }
        return true
    }

    private func enqueue(_ links: Links) {
        guard !links.isEmpty else { return }
        pending.append(links)
        usage.pending += links.count
    }

    func reclaim() -> Int { reclaim(atMost: limits.batch) }

    @discardableResult
    private func reclaim(atMost most: Int) -> Int {
        let roots = returns.state.withLock { state in
            defer { state.roots = [] }
            return state.roots
        }
        for root in roots {
            usage.revisions -= 1
            usage.bytes -= root.bytes
            enqueue(root.links)
        }
        var steps = 0
        while steps < most, var links = pending.popLast() {
            let count = min(most - steps, links.count)
            for entry in links.suffix(count) { release(entry) }
            if count < links.count {
                links.removeLast(count)
                pending.append(links)
            }
            usage.pending -= count
            steps += count
        }
        return steps
    }

    private func release(_ entry: Entry) {
        precondition(entry.references > 0, "Unbalanced snapshot page")
        entry.references -= 1
        guard entry.references == 0 else { return }
        enqueue(entry.children)
        entry.children = []
        usage.bytes -= entry.bytes
        if entry.page { usage.pages -= 1 }
        if entry.restoration { usage.restorationBytes -= entry.bytes }
        entries[entry.key] = nil
        if case .bindings(let base, _) = entry.key, leaves[base] === entry {
            leaves[base] = nil
        }
        // The reader returning its root can still hold the link.
        // Drop every payload here on the publishing owner.
        entry.value = nil
    }

    /// Source changes can keep both the layer revision and image handle.
    /// Reuse the immutable catalog across pure geometry and material edits.
    func trackImages(
        _ changes: Set<UInt64>, in tree: LayerTree,
        visit: (UInt64, PaintContentHandle, PaintContentStore.Registration?) -> Void = { _, _, _ in
        }
    ) {
        for id in changes {
            var next: [UInt64] = []
            if case .paint(let paint) = tree.layers.bindings[id] {
                // Publication already pinned the painting. A producer can
                // also drain changes without publishing a snapshot.
                if let pin = entries[.paint(paint)]?.value as? PaintContentStore.Pin {
                    visit(id, paint, pin.registration)
                    next = pin.content.imageDependencies
                } else {
                    visit(id, paint, nil)
                    next = host.paintContents.content(paint)?.imageDependencies ?? []
                }
            } else {
                visit(id, .none, nil)
            }
            let old = imagesByLayer[id] ?? []
            guard old != next else { continue }
            for handle in old {
                imageUses[handle, default: 0] -= 1
                if imageUses[handle] == 0 {
                    imageUses[handle] = nil
                    imageGeneration = nil
                }
            }
            for handle in next {
                if imageUses[handle] == nil { imageGeneration = nil }
                imageUses[handle, default: 0] += 1
            }
            imagesByLayer[id] = next.isEmpty ? nil : next
        }
    }

    private func captureImages(into keys: inout Links) -> [UInt64: ImageSource] {
        guard !imageUses.isEmpty else { return [:] }
        let previous = entries[.images(catalog)]
        if let (generation, sources) = host.images.descriptions(
            for: imageUses.keys, since: previous == nil ? nil : imageGeneration)
        {
            imageGeneration = generation
            catalog &+= 1
            var names: UInt64 = 0
            for source in sources.values { names += UInt64(source.path?.utf8.count ?? 0) }
            let bytes = UInt64(sources.count) * UInt64(MemoryLayout<(UInt64, ImageSource)>.stride)
            retain(
                .images(catalog), value: sources, bytes: names + bytes, restoration: true,
                into: &keys
            ) { children in
                for source in sources.values {
                    switch source.content {
                    case .file: break
                    case .raw(let raw): buffer(raw.pixels, restoration: true, into: &children)
                    case .encoded(let bytes): buffer(bytes, restoration: true, into: &children)
                    }
                }
            }
            return sources
        }
        guard let previous, let sources = previous.value as? [UInt64: ImageSource] else {
            preconditionFailure("Missing retained image catalog")
        }
        link(previous, into: &keys)
        return sources
    }

    private func link(_ entry: Entry, into links: inout Links) {
        entry.references += 1
        links.append(entry)
        captured += 1
    }

    func capture(_ snapshot: RenderSnapshot) -> SnapshotLease {
        var root = Root()
        snapshot.tree.layers.capture(in: self, into: &root.links)
        for order in snapshot.tree.contextRoots.values {
            order.capture(in: self, into: &root.links)
        }
        buffer(snapshot.tree.links.entries, into: &root.links)
        for array in snapshot.rootLayers.values { buffer(array, into: &root.links) }
        for array in snapshot.rootContexts.values { buffer(array, into: &root.links) }
        root.bytes =
            UInt64(MemoryLayout<RenderSnapshot>.stride)
            + UInt64(snapshot.changed.count) * UInt64(MemoryLayout<UInt64>.stride)
            + UInt64(snapshot.damage.count) * UInt64(MemoryLayout<(UInt64, DamageState)>.stride)
            + UInt64(snapshot.tree.contextRoots.count)
            * UInt64(MemoryLayout<(ContextID, LayerOrder)>.stride)
        root.bytes +=
            UInt64(snapshot.rootLayers.count + snapshot.rootContexts.count)
            * UInt64(MemoryLayout<(UInt64, [UInt64])>.stride)
        if let lock = snapshot.lockComposition {
            for contexts in lock.values {
                root.bytes +=
                    UInt64(MemoryLayout<(UInt64, Set<ContextID>)>.stride)
                    + UInt64(contexts.count) * UInt64(MemoryLayout<ContextID>.stride)
            }
        }
        let hasBindings = snapshot.tree.layers.bindings.count > 0
        if hasBindings { root.changes.reserveCapacity(snapshot.changed.count) }
        trackImages(snapshot.changed, in: snapshot.tree) { id, paint, registration in
            guard hasBindings else { return }
            root.changes.append(
                .init(
                    id: id, previous: snapshot.damage[id]?.replacedPaint ?? .none,
                    paint: paint, registration: registration))
        }
        root.bytes +=
            UInt64(root.changes.capacity)
            * UInt64(MemoryLayout<SnapshotLease.Change>.stride)
        let images = captureImages(into: &root.links)
        usage.revisions += 1
        usage.bytes += root.bytes
        return SnapshotLease(images: images, registry: host.paintContents, changes: root.changes) {
            [self, root] in
            let wake = returns.state.withLock { state in
                state.roots.append(root)
                defer { state.wake = nil }
                return state.wake
            }
            wake?()
        }
    }

    // This closure reads only the array. Inheriting MainActor here would
    // pull executor checks into the portable frame planner.
    private nonisolated static func identity<T>(_ values: [T]) -> UInt {
        values.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
    }

    func buffer<T: Sendable>(
        _ values: [T], page: Bool = false, restoration: Bool = false,
        into keys: inout Links, children: @MainActor (inout Links) -> Void = { _ in }
    ) {
        guard !values.isEmpty else { return }
        // The entry holds this exact immutable native Swift array until the
        // key is removed. Its address is only compared, never dereferenced.
        let key = Key.buffer(Self.identity(values))
        retain(
            key, value: values, bytes: UInt64(values.capacity) * UInt64(MemoryLayout<T>.stride),
            page: page, restoration: restoration, into: &keys, children: children)
    }

    private func retain(
        _ key: Key, value: any Sendable, bytes: UInt64, page: Bool = false,
        restoration: Bool = false, into keys: inout Links,
        children: @MainActor (inout Links) -> Void
    ) {
        if let existing = entries[key] {
            link(existing, into: &keys)
            return
        }
        let entry = Entry(key, value, bytes: bytes, page: page, restoration: restoration)
        entries[key] = entry
        link(entry, into: &keys)
        usage.bytes += bytes
        usage.allocations += 1
        if page { usage.pages += 1 }
        if restoration { usage.restorationBytes += bytes }
        children(&entry.children)
    }

    private final class TexturePin: Sendable {
        let handle: SnapshotHandle
        let service: SnapshotService
        init?(_ handle: SnapshotHandle, service: SnapshotService) {
            guard service.retain(handle) else { return nil }
            self.handle = handle
            self.service = service
        }
        deinit { service.release(handle) }
    }

    /// Only live pages supply links. Validate the handle itself because a
    /// deletion can shift slots and a different revision can retire first.
    func bindings(_ base: UInt64, _ values: [LayerContent], into keys: inout Links) {
        guard !values.isEmpty else { return }
        let key = Key.bindings(base, Self.identity(values))
        if let existing = entries[key] {
            link(existing, into: &keys)
            return
        }
        let previous = leaves[base]?.children ?? []
        let bytes = UInt64(
            values.capacity * MemoryLayout<LayerContent>.stride
                + MemoryLayout<(UInt64, Entry)>.stride)
        retain(key, value: values, bytes: bytes, page: true, into: &keys) { children in
            children.reserveCapacity(values.count)
            for (slot, value) in values.enumerated() {
                if slot < previous.count, case .paint(let handle) = value,
                    previous[slot].key == .paint(handle)
                {
                    link(previous[slot], into: &children)
                } else {
                    capture(value, into: &children)
                }
            }
        }
        leaves[base] = entries[key]
    }

    private func capture(_ content: LayerContent, into keys: inout Links) {
        switch content {
        case .none: break
        case .paint(let handle):
            paint(handle, into: &keys)
        case .external:
            // A surface ID never grants a new buffer use. Only the existing
            // client commitment can supply pixels after a renderer reset.
            break
        case .snapshot(let handle):
            // A captured texture lives only on its original device. Never
            // reconstruct it from the current contents of its source surface.
            guard !handle.isNone else { return }
            let key = Key.texture(handle)
            if let existing = entries[key] {
                link(existing, into: &keys)
                return
            }
            // Pin a name still waiting for its picture too: the picture can
            // arrive before this publication is drawn.
            guard let pin = TexturePin(handle, service: host.snapshots) else { return }
            retain(
                key, value: pin, bytes: UInt64(MemoryLayout<SnapshotEntry>.stride), into: &keys
            ) { _ in }
        }
    }

    private func paint(_ handle: PaintContentHandle, into keys: inout Links) {
        let key = Key.paint(handle)
        if let existing = entries[key] {
            link(existing, into: &keys)
            return
        }
        guard let paint = host.paintContents.pin(handle) else { return }
        retain(
            key, value: paint, bytes: UInt64(MemoryLayout<PaintContentStore.Content>.stride),
            restoration: true, into: &keys
        ) { children in
            paint.content.capture(in: self, into: &children)
            for command in paint.content.commands where command.shading == .effect {
                if let source = host.runtimeEffects.source(command.effectHandle) {
                    retain(
                        .effect(command.effectHandle), value: source,
                        bytes: UInt64(source.sksl.utf8.count),
                        restoration: true, into: &children
                    ) { _ in }
                }
            }
        }
    }
}
