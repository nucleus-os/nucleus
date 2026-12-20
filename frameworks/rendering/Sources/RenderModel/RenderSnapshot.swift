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

/// A snapshot's picture: its opaque texture, size and provenance.
package struct SnapshotEntry: Equatable, Sendable {
    package var texture: TextureHandle
    package var size: Bounds
    package var provenance: SnapshotProvenance = .unknown

    package init(
        texture: TextureHandle,
        size: Bounds,
        provenance: SnapshotProvenance = .unknown
    ) {
        self.texture = texture
        self.size = size
        self.provenance = provenance
    }
}

/// Snapshots by name. Whoever wants one reserves its name and can give that
/// to layers at once. The renderer fills in the picture when it has taken it,
/// and until then the name draws nothing.
///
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

    private struct Registration {
        var references: UInt32 = 1
        /// Nil until the renderer has taken the picture.
        var picture: (entry: SnapshotEntry, retirement: Retirement)?
    }

    private struct State {
        var registrations: [SnapshotHandle: Registration] = [:]
        var nextHandle: UInt64 = 1
    }

    private let state = Lock(State())

    /// Number of names in use, filled or not. This is an ownership counter,
    /// not a frame-timing metric: structural lifecycle tests use it to prove
    /// that transition teardown returns the registry to baseline.
    package var liveCount: Int {
        state.withLock { $0.registrations.count }
    }

    package init() {}

    /// Resolve a handle to its picture; nil for `none`, a name nothing holds
    /// any more and one that has no picture yet.
    package func resolve(_ handle: SnapshotHandle) -> SnapshotEntry? {
        if handle.isNone { return nil }
        return state.withLock { $0.registrations[handle]?.picture?.entry }
    }

    /// Hold `handle`, filled or not. False when nothing held it any more.
    @discardableResult
    package func retain(_ handle: SnapshotHandle) -> Bool {
        state.withLock { state in
            guard state.registrations[handle] != nil else { return false }
            state.registrations[handle]?.references += 1
            return true
        }
    }

    /// Detach under the lock. Retirement can synchronously reenter this service.
    package func release(_ handle: SnapshotHandle) {
        let removed = state.withLock { state -> Retirement? in
            guard let count = state.registrations[handle]?.references else { return nil }
            if count > 1 {
                state.registrations[handle]?.references -= 1
                return nil
            }
            return state.registrations.removeValue(forKey: handle)?.picture?.retirement
        }
        withExtendedLifetime(removed) {}
    }

    package func releaseAll() {
        let removed = state.withLock {
            let registrations = $0.registrations
            $0.registrations = [:]
            return registrations
        }
        withExtendedLifetime(removed) {}
    }

    /// Name a snapshot whose picture does not exist yet. The caller holds the
    /// name's one reference.
    package func reserve() -> SnapshotHandle {
        state.withLock { state in
            let handle = SnapshotHandle(raw: state.nextHandle)
            state.nextHandle += 1
            state.registrations[handle] = Registration()
            return handle
        }
    }

    /// Give `handle` its picture, which it takes once. `retire` runs when
    /// nothing holds the name any more: at once when that is already so.
    package func fill(
        _ handle: SnapshotHandle, with texture: TextureHandle, size: Bounds,
        provenance: SnapshotProvenance = .unknown, retire: @escaping Retire
    ) {
        let retirement = Retirement(texture: texture, retire: retire)
        state.withLock { state in
            precondition(
                state.registrations[handle]?.picture == nil, "a snapshot takes one picture")
            state.registrations[handle]?.picture = (
                SnapshotEntry(texture: texture, size: size, provenance: provenance), retirement
            )
        }
        withExtendedLifetime(retirement) {}
    }
}
