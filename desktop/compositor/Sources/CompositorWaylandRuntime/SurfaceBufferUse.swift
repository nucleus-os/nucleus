internal import CompositorServer
import WaylandServer
import Tracy
import WaylandServerDispatch

extension WaylandBorrowedObject where Interface == WlBufferServer {
    func retainBuffer() -> WaylandResourceReference<WlBufferServer>? {
        if let shm = owner(as: WaylandShmBuffer.self) {
            return retainedReference(retaining: shm)
        }
        return retainedReference(retaining: owner(as: DmabufBuffer.self))
    }
}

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
        var firstUse: UInt64 = 0
        init(_ reference: WaylandResourceReference<WlBufferServer>) { self.reference = reference }
    }

    private var serial: UInt64 = 0
    private var groups: [Key: Group] = [:]

    func begin(
        _ buffer: WaylandResourceReference<WlBufferServer>,
        callbacks: [WaylandResourceReference<WlCallbackServer>], releasePoint: RenderSyncPoint?
    ) -> SurfaceBufferUse {
        guard let client = buffer.clientID, let object = buffer.objectID else {
            return SurfaceBufferUse(callbacks: callbacks, releasePoint: releasePoint, release: {})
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
        serial &+= 1
        if group.count == 1 { group.firstUse = serial }
        return SurfaceBufferUse(
            serial: serial, groupID: group.firstUse, callbacks: callbacks,
            releasePoint: releasePoint
        ) { [weak self] in
            group.count -= 1
            guard group.count == 0 else { return }
            // A deleted object may already have a successor at the same ID.
            if self?.groups[key] === group { self?.groups[key] = nil }
            if group.reference.isLive {
                group.reference.handle.sendRelease()
                if Trace.enabled { Trace.plot("frame.release_group", group.firstUse) }
            }
        }
    }
}

/// A commit owns its callbacks even after destruction of the buffer.
@MainActor
final class SurfaceBufferUse {
    let serial: UInt64
    let groupID: UInt64
    private(set) var read: WaylandShmRead?
    private var callbacks: [WaylandResourceReference<WlCallbackServer>]
    private var release: (() -> Void)?
    let releasePoint: RenderSyncPoint?
    var isReleased: Bool { release == nil }

    fileprivate init(
        serial: UInt64 = 0, groupID: UInt64 = 0,
        callbacks: [WaylandResourceReference<WlCallbackServer>], releasePoint: RenderSyncPoint?,
        release: @escaping () -> Void
    ) {
        self.serial = serial
        self.groupID = groupID
        self.callbacks = callbacks
        self.releasePoint = releasePoint
        self.release = release
    }

    /// Transfer release to the job before entering a synchronized cache.
    /// A superseded use can silence delivery but cannot release active I/O.
    func startRead(
        _ buffer: WaylandShmBuffer, update: WaylandShmUpdate,
        completed: @escaping @MainActor () -> Void
    ) -> Bool {
        read = buffer.read(
            update: update, retire: { [self] in releaseClient() }, completed: completed)
        return read != nil
    }

    func finish() {
        if let read {
            read.discard()
            return
        }
        releaseClient()
    }

    private func releaseClient() {
        guard let release else { return }
        self.release = nil
        if Trace.enabled { Trace.plot("frame.release_use", serial) }
        if let releasePoint { releasePoint.timeline.signal(point: releasePoint.point) }
        release()
        for callback in callbacks where callback.isLive {
            callback.handle.sendDone(callback_data: 0)
            callback.destroy()
        }
        callbacks.removeAll()
    }
}
