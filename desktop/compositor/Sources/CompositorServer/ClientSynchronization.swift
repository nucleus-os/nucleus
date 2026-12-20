/// A client's DRM syncobj timeline as the desktop imported it. The kernel
/// handle is destroyed with the last reference, and every sync point on the
/// timeline retains it, so a point can always be waited on or signaled.
@MainActor
package protocol ClientTimeline: AnyObject, Sendable {
    func signal(point: UInt64)
    /// The fence at `point` as a sync_file the caller owns. Nil when no fence
    /// has reached it.
    func fence(at point: UInt64) -> Int32?
    /// A descriptor, owned by the caller, that turns readable once `point`
    /// signals. Nil when one cannot be made. A fence already at the point is
    /// asked to signal by `deadlineNs` on `CLOCK_MONOTONIC`.
    func readinessDescriptor(point: UInt64, deadlineNs: UInt64) -> Int32?
}

/// A point on an imported timeline: the acquire point a client's rendering
/// signals, or the release point its buffer's last reader does.
package struct ClientSyncPoint: Equatable, Sendable {
    package let timeline: any ClientTimeline
    package let point: UInt64

    package init(timeline: any ClientTimeline, point: UInt64) {
        self.timeline = timeline
        self.point = point
    }

    package static func == (lhs: ClientSyncPoint, rhs: ClientSyncPoint) -> Bool {
        lhs.timeline === rhs.timeline && lhs.point == rhs.point
    }
}

/// How the desktop learns that clients finished rendering and tells them
/// their buffers are free. It belongs to the desktop, so a commit waits and a
/// buffer returns whatever the renderer is doing: the renderer gets a fence
/// with each import and reports the end of each use.
@MainActor
package protocol ClientSynchronization: AnyObject {
    /// Import the syncobj timeline a client exported as `fd`, which stays the
    /// caller's. Nil when it is not one.
    func importTimeline(fd: Int32) -> (any ClientTimeline)?
    /// A descriptor, owned by the caller, that turns readable once the writes
    /// the DMA-BUF `planeFD`'s implicit reservation holds have finished. Nil
    /// when one cannot be made. Its fences are asked to signal by
    /// `deadlineNs` on `CLOCK_MONOTONIC`, the latch they must make.
    func readinessDescriptor(dmabufPlane planeFD: Int32, deadlineNs: UInt64) -> Int32?
}
