import WaylandServer
import WaylandServerDispatch

/// One live wl_buffer can be attached on several surfaces, including
/// synchronized children whose updates have not reached their parent yet.
@MainActor
final class SurfaceBufferUses {
    private struct Key: Hashable {
        let client: WaylandClientID
        let object: UInt32
    }

    private final class Group {
        let reference: WaylandResourceReference<WlBufferServer>
        var count = 0
        init(_ reference: WaylandResourceReference<WlBufferServer>) { self.reference = reference }
    }

    private var groups: [Key: Group] = [:]

    func begin(
        _ buffer: WaylandResourceReference<WlBufferServer>,
        callbacks: [WaylandResourceReference<WlCallbackServer>]
    ) -> SurfaceBufferUse {
        guard let client = buffer.clientID, let object = buffer.objectID else {
            return SurfaceBufferUse(callbacks: callbacks, release: {})
        }
        let key = Key(client: client, object: object)
        let group: Group
        if let live = groups[key], live.reference.isLive {
            group = live
        } else {
            group = Group(buffer)
            groups[key] = group
        }
        group.count += 1
        return SurfaceBufferUse(callbacks: callbacks) { [weak self] in
            group.count -= 1
            guard group.count == 0 else { return }
            // A deleted object may already have a successor at the same ID.
            if self?.groups[key] === group { self?.groups[key] = nil }
            if group.reference.isLive { group.reference.handle.sendRelease() }
        }
    }
}

/// A commit owns its callbacks even after destruction of the buffer.
@MainActor
final class SurfaceBufferUse {
    private var callbacks: [WaylandResourceReference<WlCallbackServer>]
    private var release: (() -> Void)?

    fileprivate init(
        callbacks: [WaylandResourceReference<WlCallbackServer>], release: @escaping () -> Void
    ) {
        self.callbacks = callbacks
        self.release = release
    }

    func finish() {
        guard let release else { return }
        self.release = nil
        release()
        for callback in callbacks where callback.isLive {
            callback.handle.sendDone(callback_data: 0)
            callback.destroy()
        }
        callbacks.removeAll()
    }
}
