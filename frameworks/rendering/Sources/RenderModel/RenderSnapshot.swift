//
// `SnapshotService` owns immutable handles used by `.snapshot` layer contents.
// Entries carry an opaque `TextureHandle` plus size and provenance; GPU-resource
// pointers never cross this boundary.
//
// `TextureHandle` (canonically `composition_plan.TextureHandle`) is defined here
// as its first Swift consumer.

internal import BitmeadowSynchronization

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

/// Textures that nothing shows any more, until the renderer that owns them
/// takes them. Whoever lets go last adds one, on any thread.
package final class RetiredTextures: Sendable {
    private let textures = Lock([TextureHandle]())

    package init() {}

    package var isEmpty: Bool { textures.withLock { $0.isEmpty } }

    /// Every texture retired since the last call, oldest first.
    package func take() -> [TextureHandle] {
        textures.withLock { textures in
            let taken = textures
            textures = []
            return taken
        }
    }

    fileprivate func add(_ texture: TextureHandle) {
        textures.withLock { $0.append(texture) }
    }
}

/// Snapshots by name. Whoever wants one reserves its name and can give that
/// to layers at once. Each renderer that shows it fills in a picture of its
/// own when it has taken it, and until then the name draws nothing there.
///
/// The last reference can belong to either a layer or a renderer, so the
/// registration keeps where each texture retires, never its caller.
package final class SnapshotService: Sendable {
    private struct Registration {
        var references: UInt32 = 1
        /// The picture each renderer took, by where its textures retire:
        /// every GPU that shows the name takes one of its own.
        var pictures: [ObjectIdentifier: (entry: SnapshotEntry, retired: RetiredTextures)] = [:]

        func retire() {
            for picture in pictures.values { picture.retired.add(picture.entry.texture) }
        }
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

    /// Resolve a handle to the picture the renderer whose textures retire
    /// into `retired` took; nil for `none`, a name nothing holds any more and
    /// one that renderer has no picture of yet.
    package func resolve(_ handle: SnapshotHandle, in retired: RetiredTextures) -> SnapshotEntry? {
        if handle.isNone { return nil }
        return state.withLock {
            $0.registrations[handle]?.pictures[ObjectIdentifier(retired)]?.entry
        }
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

    package func release(_ handle: SnapshotHandle) {
        let removed = state.withLock { state -> Registration? in
            guard let count = state.registrations[handle]?.references else { return nil }
            if count > 1 {
                state.registrations[handle]?.references -= 1
                return nil
            }
            return state.registrations.removeValue(forKey: handle)
        }
        removed?.retire()
    }

    package func releaseAll() {
        let removed = state.withLock {
            let registrations = $0.registrations
            $0.registrations = [:]
            return registrations
        }
        for registration in removed.values { registration.retire() }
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

    /// Give `handle` the picture a renderer took, whose textures retire into
    /// `retired`: one per renderer. The texture goes to `retired` when
    /// nothing holds the name any more: at once when that is already so.
    package func fill(
        _ handle: SnapshotHandle, with texture: TextureHandle, size: Bounds,
        provenance: SnapshotProvenance = .unknown, retiringInto retired: RetiredTextures
    ) {
        let entry = SnapshotEntry(texture: texture, size: size, provenance: provenance)
        let renderer = ObjectIdentifier(retired)
        let isWanted = state.withLock { state in
            guard let registration = state.registrations[handle] else { return false }
            precondition(
                registration.pictures[renderer] == nil, "a renderer takes one picture of a name")
            state.registrations[handle]?.pictures[renderer] = (entry, retired)
            return true
        }
        if !isWanted { retired.add(texture) }
    }
}
