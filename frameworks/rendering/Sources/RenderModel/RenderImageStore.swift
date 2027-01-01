// The GPU-independent Swift image store.
//
// The layers `ImageRegistrar` registers an image by *description* — a file path,
// encoded bytes, or raw pixels — never by a decoded Skia object. So the store
// stays GPU-independent: it holds the description plus a refcount keyed by an
// opaque handle, and the renderer decodes/uploads lazily at rasterization time
// (when a paint `.image` command references the handle). Registration therefore
// works in a headless bring-up where no Graphite recorder exists.

internal import BitmeadowSynchronization

/// Where an image's bytes come from.
package enum ImageContent: Equatable, Sendable {
    /// A file to decode. The overwhelmingly common case.
    case file(path: String)
    /// Encoded bytes already in memory — a `data:` URI, or anything else that
    /// arrives as a blob with no path to point at.
    case encoded(bytes: [UInt8])
    /// Decoded pixels, as notifications deliver them over D-Bus.
    case raw(RawPixelBuffer)
}

/// A registered image source: what to draw, and the bounds to decode within.
package struct ImageSource: Equatable, Sendable {
    package var content: ImageContent
    package var maxWidth: UInt32
    package var maxHeight: UInt32

    package init(content: ImageContent, maxWidth: UInt32 = 0, maxHeight: UInt32 = 0) {
        self.content = content
        if case .raw(let buffer) = content {
            self.maxWidth =
                maxWidth > 0
                ? maxWidth
                : UInt32(clamping: buffer.width)
            self.maxHeight =
                maxHeight > 0
                ? maxHeight
                : UInt32(clamping: buffer.height)
        } else {
            self.maxWidth = maxWidth
            self.maxHeight = maxHeight
        }
    }

    package init(path: String, maxWidth: UInt32, maxHeight: UInt32) {
        self.init(content: .file(path: path), maxWidth: maxWidth, maxHeight: maxHeight)
    }

    /// The file path, when this source is one. Nil for in-memory sources.
    package var path: String? {
        if case .file(let path) = content { return path }
        return nil
    }

    /// What two registrations must share to be one registration, for a source
    /// that has a name: its path, and its bounds, because they are part of
    /// what gets decoded.
    ///
    /// In-memory content has none. Its bytes are not a name: reading them all
    /// to derive one costs every registration a pass over the image, and two
    /// buffers that agree on a digest are still two images. Each registration
    /// of bytes is therefore its own, and whoever holds a registration shares
    /// it by sharing the handle.
    var name: ImageSourceName? {
        guard case .file(let path) = content else { return nil }
        return ImageSourceName(path: path, maxWidth: maxWidth, maxHeight: maxHeight)
    }
}

/// The identity of a named image source. Compared exactly.
struct ImageSourceName: Hashable, Sendable {
    var path: String
    var maxWidth: UInt32
    var maxHeight: UInt32
}

package enum ImageStoreMutation: Equatable, Sendable {
    case retry(handle: UInt64)
    case replace(handle: UInt64, source: ImageSource)
    case evict(handle: UInt64)
}

/// Refcounted registry of image sources keyed by an opaque handle. The renderer
/// reads `source(_:)` to decode/upload at frame time; decode/cache is the
/// renderer's job.
package final class ImageStore: Sendable {
    private struct Entry {
        var source: ImageSource
        var refs: UInt32
    }

    private struct State {
        var entries: [UInt64: Entry] = [:]
        var byName: [ImageSourceName: UInt64] = [:]
        var nextHandle: UInt64 = 1
        var generation: UInt64 = 0
        var mutations: [ImageStoreMutation] = []
    }

    private let state = Lock(State())

    package init() {}

    package var count: Int {
        state.withLock { $0.entries.count }
    }

    /// Register an image source, returning its handle at refcount ≥1. A repeat
    /// registration of the same named source bumps the existing refcount;
    /// in-memory content always takes a new handle. The cost does not depend
    /// on the size of the content.
    @discardableResult
    package func register(_ source: ImageSource) -> UInt64 {
        let name = source.name
        return state.withLock { state in
            if let name, let handle = state.byName[name] {
                state.entries[handle]!.refs &+= 1
                return handle
            }
            let handle = state.nextHandle
            state.nextHandle &+= 1
            if state.nextHandle == 0 { state.nextHandle = 1 }
            state.generation &+= 1
            state.entries[handle] = Entry(source: source, refs: 1)
            if let name { state.byName[name] = handle }
            return handle
        }
    }

    /// Add one ref. No-op for an unknown handle. Mirrors `retain`.
    package func retain(_ handle: UInt64) {
        state.withLock {
            guard $0.entries[handle] != nil else { return }
            $0.entries[handle]!.refs &+= 1
        }
    }

    /// Drop one ref; evict at zero. No-op for an unknown handle. Mirrors `release`.
    package func release(_ handle: UInt64) {
        state.withLock { state in
            guard var entry = state.entries[handle] else { return }
            if entry.refs > 1 {
                entry.refs -= 1
                state.entries[handle] = entry
            } else {
                if let name = entry.source.name { state.byName[name] = nil }
                state.generation &+= 1
                state.entries[handle] = nil
                state.mutations.append(.evict(handle: handle))
            }
        }
    }

    /// Start a new generation for the same source-bound handle.
    ///
    /// Failure is terminal until this operation is requested explicitly.
    @discardableResult
    package func retry(_ handle: UInt64) -> Bool {
        state.withLock { state in
            guard state.entries[handle] != nil else { return false }
            state.mutations.append(.retry(handle: handle))
            return true
        }
    }

    /// Preserve a handle while replacing its source intentionally.
    ///
    /// Ordinary registration of a different source allocates a different
    /// handle. Replacement refuses to steal a name already owned by another
    /// live handle.
    @discardableResult
    package func replace(
        _ handle: UInt64,
        with source: ImageSource
    ) -> Bool {
        let name = source.name
        return state.withLock { state in
            guard var entry = state.entries[handle] else { return false }
            if let name, let owner = state.byName[name], owner != handle {
                return false
            }
            if let old = entry.source.name { state.byName[old] = nil }
            state.generation &+= 1
            entry.source = source
            state.entries[handle] = entry
            if let name { state.byName[name] = handle }
            state.mutations.append(
                .replace(
                    handle: handle,
                    source: source))
            return true
        }
    }

    /// The source registered for `handle`, or nil if unknown. The renderer
    /// decodes/uploads this at rasterization time.
    package func source(_ handle: UInt64) -> ImageSource? {
        state.withLock { $0.entries[handle]?.source }
    }

    /// Capture all referenced descriptions under one lock. Mutation draining
    /// belongs to the renderer and cannot consume this publication signal.
    func descriptions(
        for handles: Dictionary<UInt64, Int>.Keys, since generation: UInt64?
    ) -> (UInt64, [UInt64: ImageSource])? {
        state.withLock { state in
            guard state.generation != generation else { return nil }
            var result: [UInt64: ImageSource] = [:]
            for handle in handles { result[handle] = state.entries[handle]?.source }
            return (state.generation, result)
        }
    }

    package var hasPendingMutations: Bool { state.withLock { !$0.mutations.isEmpty } }

    /// Take explicit lifecycle mutations since the prior render-owner drain.
    package func takeMutations() -> [ImageStoreMutation] {
        state.withLock {
            let mutations = $0.mutations
            $0.mutations.removeAll(keepingCapacity: true)
            return mutations
        }
    }
}
