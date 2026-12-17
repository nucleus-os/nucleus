//
// `SnapshotService` owns immutable handles used by `.snapshot` layer contents.
// Entries carry an opaque `TextureHandle` plus size and provenance; GPU-resource
// pointers never cross this boundary.
//
// `TextureHandle` (canonically `composition_plan.TextureHandle`) is defined here
// as its first Swift consumer.

internal import NucleusSynchronization

/// Opaque render-resource texture handle. Mirrors `composition_plan.TextureHandle`
/// (`enum(u64)`).
package struct TextureHandle: Equatable, Hashable, Sendable {
    package var raw: UInt64 = 0
    package init(raw: UInt64 = 0) { self.raw = raw }
}

/// How a snapshot's backing texture was produced. Mirrors `SnapshotProvenance`.
package enum SnapshotProvenance: Equatable, Sendable {
    case unknown
    case liveClientSurface(ClientSurfaceID)
    case renderTexture
}

/// A registered snapshot: its opaque texture, size, provenance, and refcount.
/// Mirrors `SnapshotEntry`.
package struct SnapshotEntry: Equatable, Sendable {
    package var texture: TextureHandle
    package var size: Bounds
    package var provenance: SnapshotProvenance = .unknown
    package var refcount: UInt32 = 1

    package init(
        texture: TextureHandle,
        size: Bounds,
        provenance: SnapshotProvenance = .unknown,
        refcount: UInt32 = 1
    ) {
        self.texture = texture
        self.size = size
        self.provenance = provenance
        self.refcount = refcount
    }
}

/// The last reference can belong to either a layer or the renderer.
/// Keep the retirement with the registration, never with its caller.
package final class SnapshotService: Sendable {
    // The browser uses one executor and unshared memory. Its snapshots
    // retire inline. Native workers must hand retirement to the main actor.
    #if arch(wasm32)
    package typealias Retire = @Sendable (TextureHandle) -> Void
    #else
    package typealias Retire = @MainActor @Sendable (TextureHandle) -> Void
    #endif

    #if !arch(wasm32)
    @MainActor
    #endif
    private final class Retirement: Sendable {
        let texture: TextureHandle
        let retire: Retire

        nonisolated init(
            texture: TextureHandle, retire: @escaping Retire
        ) {
            self.texture = texture
            self.retire = retire
        }

        #if arch(wasm32)
        deinit { retire(texture) }
        #else
        isolated deinit { retire(texture) }
        #endif
    }

    private struct State {
        var entries: [SnapshotHandle: (entry: SnapshotEntry, retirement: Retirement)] = [:]
        var nextHandle: UInt64 = 1
        var backdropCaptureBlocks: UInt64 = 0
    }

    private let state = Lock(State())

    /// Capture attempts blocked because the layer was a backdrop. Mirrors
    /// `backdrop_capture_blocks`.
    package var backdropCaptureBlocks: UInt64 {
        get { state.withLock { $0.backdropCaptureBlocks } }
        set { state.withLock { $0.backdropCaptureBlocks = newValue } }
    }

    /// Number of live snapshot resources. This is an ownership counter, not a
    /// frame-timing metric: structural lifecycle tests use it to prove that
    /// transition teardown returns the registry to baseline.
    package var liveCount: Int {
        state.withLock { $0.entries.count }
    }

    package init() {}

    /// Resolve a handle to its entry, or `nil` for `none`/unknown. Mirrors
    /// `resolve`.
    package func resolve(_ handle: SnapshotHandle) -> SnapshotEntry? {
        if handle.isNone { return nil }
        return state.withLock { $0.entries[handle]?.entry }
    }

    package func retain(_ handle: SnapshotHandle) {
        state.withLock { $0.entries[handle]?.entry.refcount += 1 }
    }

    /// Detach under the lock. Retirement can synchronously reenter this service.
    package func release(_ handle: SnapshotHandle) {
        let removed = state.withLock { state -> Retirement? in
            guard let count = state.entries[handle]?.entry.refcount else { return nil }
            if count > 1 {
                state.entries[handle]?.entry.refcount -= 1
                return nil
            }
            return state.entries.removeValue(forKey: handle)?.retirement
        }
        withExtendedLifetime(removed) {}
    }

    package func releaseAll() {
        let removed = state.withLock {
            let entries = $0.entries
            $0.entries = [:]
            return entries
        }
        withExtendedLifetime(removed) {}
    }

    package func registerTextureHandle(
        _ texture: TextureHandle, size: Bounds, provenance: SnapshotProvenance = .unknown,
        retire: @escaping Retire
    ) -> SnapshotHandle {
        let retirement = Retirement(texture: texture, retire: retire)
        return state.withLock { state in
            let handle = SnapshotHandle(raw: state.nextHandle)
            state.nextHandle += 1
            let entry = SnapshotEntry(texture: texture, size: size, provenance: provenance)
            state.entries[handle] = (entry, retirement)
            return handle
        }
    }
}
