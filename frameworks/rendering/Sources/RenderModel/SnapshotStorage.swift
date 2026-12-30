internal import NucleusSynchronization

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

    fileprivate init(images: [UInt64: ImageSource], retire: @escaping @Sendable () -> Void) {
        self.images = images
        self.retire = retire
    }

    deinit { retire() }
}

/// A retained page owns one reference to each child. New revisions visit
/// shared pages once at the frontier and never enumerate their descendants.
@MainActor
final class SnapshotStorage {
    enum Key: Hashable, Sendable {
        case buffer(UInt)
        case binding(ObjectIdentifier)
        case paint(PaintContentHandle)
        case texture(SnapshotHandle)
        case effect(UInt64)
        case images(UInt64)
    }

    struct Root: Sendable {
        var keys: [Key] = []
        var bytes: UInt64 = 0
    }

    private final class Entry {
        let value: any Sendable
        let bytes: UInt64
        let page: Bool
        let restoration: Bool
        var children: [Key] = []
        var references = 1

        init(_ value: any Sendable, bytes: UInt64, page: Bool, restoration: Bool) {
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
    // Enqueue whole lists in constant time, even for image catalogs with
    // many members. Each step visits just one incoming edge.
    private var pending: [ArraySlice<Key>] = []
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

    private func enqueue(_ keys: [Key]) {
        guard !keys.isEmpty else { return }
        pending.append(keys[...])
        usage.pending += keys.count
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
            enqueue(root.keys)
        }
        var steps = 0
        while steps < most, !pending.isEmpty {
            let key = pending[pending.count - 1].removeFirst()
            if pending.last?.isEmpty == true { pending.removeLast() }
            usage.pending -= 1
            steps += 1
            guard let entry = entries[key] else { preconditionFailure("Unbalanced snapshot page") }
            entry.references -= 1
            guard entry.references == 0 else { continue }
            enqueue(entry.children)
            usage.bytes -= entry.bytes
            if entry.page { usage.pages -= 1 }
            if entry.restoration { usage.restorationBytes -= entry.bytes }
            entries[key] = nil
        }
        return steps
    }

    /// Source changes can keep both the layer revision and image handle.
    /// Reuse the immutable catalog across pure geometry and material edits.
    func trackImages(_ changes: Set<UInt64>, in tree: LayerTree) {
        for id in changes {
            var next: [UInt64] = []
            if case .paint(let paint) = tree.layers.bindings[id] {
                next = host.paintContents.content(paint)?.imageDependencies ?? []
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

    private func captureImages(into keys: inout [Key]) -> [UInt64: ImageSource] {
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
        previous.references += 1
        link(.images(catalog), into: &keys)
        return sources
    }

    private func link(_ key: Key, into keys: inout [Key]) {
        keys.append(key)
        captured += 1
    }

    func capture(_ snapshot: RenderSnapshot) -> SnapshotLease {
        var root = Root()
        snapshot.tree.layers.capture(in: self, into: &root.keys)
        for order in snapshot.tree.contextRoots.values {
            order.capture(in: self, into: &root.keys)
        }
        buffer(snapshot.tree.links.entries, into: &root.keys)
        for array in snapshot.rootLayers.values { buffer(array, into: &root.keys) }
        for array in snapshot.rootContexts.values { buffer(array, into: &root.keys) }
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
        trackImages(snapshot.changed, in: snapshot.tree)
        let images = captureImages(into: &root.keys)
        usage.revisions += 1
        usage.bytes += root.bytes
        return SnapshotLease(images: images) { [self, root] in
            let wake = returns.state.withLock { state in
                state.roots.append(root)
                defer { state.wake = nil }
                return state.wake
            }
            wake?()
        }
    }

    private nonisolated static func identity<T>(_ values: [T]) -> Key {
        values.withUnsafeBufferPointer { Key.buffer(UInt(bitPattern: $0.baseAddress)) }
    }

    func buffer<T: Sendable>(
        _ values: [T], page: Bool = false, restoration: Bool = false,
        into keys: inout [Key], children: @MainActor (inout [Key]) -> Void = { _ in }
    ) {
        guard !values.isEmpty else { return }
        // The entry holds this exact immutable native Swift array until the
        // key is removed. Its address is only compared, never dereferenced.
        let key = Self.identity(values)
        retain(
            key, value: values, bytes: UInt64(values.capacity) * UInt64(MemoryLayout<T>.stride),
            page: page, restoration: restoration, into: &keys, children: children)
    }

    private func retain(
        _ key: Key, value: any Sendable, bytes: UInt64, page: Bool = false,
        restoration: Bool = false, into keys: inout [Key],
        children: @MainActor (inout [Key]) -> Void
    ) {
        link(key, into: &keys)
        if let existing = entries[key] {
            existing.references += 1
            return
        }
        let entry = Entry(value, bytes: bytes, page: page, restoration: restoration)
        entries[key] = entry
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

    func capture(_ binding: ContentBindings.Binding, into keys: inout [Key]) {
        retain(
            .binding(ObjectIdentifier(binding)), value: binding,
            bytes: UInt64(MemoryLayout<LayerContent>.stride), into: &keys
        ) { children in
            capture(binding.content, into: &children)
        }
    }

    private func capture(_ content: LayerContent, into keys: inout [Key]) {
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
                existing.references += 1
                link(key, into: &keys)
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

    private func paint(_ handle: PaintContentHandle, into keys: inout [Key]) {
        let key = Key.paint(handle)
        if let existing = entries[key] {
            existing.references += 1
            link(key, into: &keys)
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
