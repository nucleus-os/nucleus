// When queued content updates apply. A `wp_fifo_v1` barrier and a
// `wp_commit_timer_v1` timestamp hold a surface's updates in its queue; this
// releases them at output latches, and on a timer while the surface is shown
// nowhere.

internal import NucleusCompositorServer

/// One latch: the time it runs at and the presentation each output composing
/// now aims at.
struct ContentLatch {
    let nowNs: UInt64
    let targets: [UInt64: UInt64]
}

extension WlCompositor {
    /// How often a barrier clears while its surface is shown nowhere.
    static let hiddenBarrierIntervalNs: UInt64 = 1_000_000_000

    /// How far past a refresh a timestamp may fall and still present at it.
    /// A client stamps the refresh it aims at from presentation feedback, so
    /// its timestamp and the compositor's grid agree to within rounding; a
    /// quarter refresh keeps a stamp at the refresh it names without moving
    /// any stamp more than that before its time.
    static func timestampSlack(refreshNs: UInt64) -> UInt64 { refreshNs / 4 }

    /// The time the outputs' clocks read.
    func contentClockNow() -> UInt64 { host.server.layout.now() }

    /// The outputs whose frames show `surface`'s window.
    func displaysShowing(_ surface: WlSurface) -> [Display] {
        guard let feeder = host.feeder else { return [] }
        let root = rootSurface(of: surface).objectId
        return host.server.layout.displays.filter {
            feeder.shownRootSurfaceIDs(outputID: $0.id).contains(root)
        }
    }

    /// Whether `update` may apply now: at `latch`, or between latches when
    /// nil.
    ///
    /// An update waiting for the barrier is not ready while it is set. A
    /// timestamped update is ready once a frame of an output showing the
    /// surface aims at or after its timestamp: the frame composing at
    /// `latch`, or between latches the next frame the output can make. A
    /// surface shown nowhere has no frame to aim at, and its timestamp is
    /// ready when the time comes.
    func contentUpdateIsReady(
        _ update: SurfaceTransaction, of surface: WlSurface, at latch: ContentLatch?
    ) -> Bool {
        let constraints = update.constraints
        guard constraints.constrainsTiming else { return true }
        if constraints.waitsForBarrier, surface.fifoBarrierSetNs != nil { return false }
        guard let timestamp = constraints.timestampNs else { return true }
        let nowNs = latch?.nowNs ?? contentClockNow()
        let showing = displaysShowing(surface)
        guard !showing.isEmpty else { return nowNs >= timestamp }
        return showing.contains { display in
            let target: UInt64
            if let latch {
                guard let latchTarget = latch.targets[display.id] else { return false }
                target = latchTarget
            } else {
                target = display.clock.target(composingNoEarlierThan: nowNs)
            }
            return target &+ Self.timestampSlack(refreshNs: display.clock.refreshNs) >= timestamp
        }
    }

    /// Follows `surface` until its queue empties and its barrier clears, and
    /// arms the latch it waits for.
    func trackTimedSurface(_ surface: WlSurface) {
        if !timedSurfaces.contains(where: { $0.value === surface }) {
            timedSurfaces.append(WeakReference(surface))
        }
        scheduleContentLatch(for: surface)
    }

    /// Before the scene publishes at a latch: every queued update ready at
    /// it applies, so it shows in the frame composing now.
    func latchContentUpdates(_ latch: ContentLatch) {
        for surface in liveTimedSurfaces() {
            surface.applyReadyContentUpdates(at: latch)
        }
    }

    /// After the outputs composing at a latch sampled their frames: the
    /// barriers of surfaces the latch showed clear, since their content is
    /// active for the refresh, and the updates they held apply for the next
    /// frame. Nothing applies between the sampling and this, so every barrier
    /// it clears belongs to content the frame latched.
    func finishContentLatch(_ latch: ContentLatch) {
        let surfaces = liveTimedSurfaces()
        for surface in surfaces where surface.fifoBarrierSetNs != nil {
            if displaysShowing(surface).contains(where: { latch.targets[$0.id] != nil }) {
                surface.fifoBarrierSetNs = nil
            }
        }
        for surface in surfaces {
            surface.applyReadyContentUpdates(at: nil)
        }
        settleTimedSurfaces()
    }

    /// Between latches: a surface shown nowhere clears its barrier once a
    /// second and applies what is ready, so a client's queue progresses
    /// while no output shows it.
    func serviceContentUpdates(nowNs: UInt64) {
        for surface in liveTimedSurfaces() where displaysShowing(surface).isEmpty {
            if let setNs = surface.fifoBarrierSetNs,
                nowNs >= setNs &+ Self.hiddenBarrierIntervalNs
            {
                surface.fifoBarrierSetNs = nil
            }
            surface.applyReadyContentUpdates(at: nil)
        }
        settleTimedSurfaces()
    }

    /// When a surface shown nowhere next has an update to release, if one
    /// does.
    var nextContentDeadlineNs: UInt64? {
        liveTimedSurfaces().compactMap { surface -> UInt64? in
            guard let head = surface.contentQueue.first,
                displaysShowing(surface).isEmpty
            else { return nil }
            if head.constraints.waitsForBarrier, let setNs = surface.fifoBarrierSetNs {
                return setNs &+ Self.hiddenBarrierIntervalNs
            }
            return head.constraints.timestampNs
        }.min()
    }

    private func liveTimedSurfaces() -> [WlSurface] {
        timedSurfaces.compactMap(\.value)
    }

    /// Stops following surfaces with nothing queued and no barrier, and arms
    /// the latch each remaining queue waits for.
    private func settleTimedSurfaces() {
        timedSurfaces.removeAll { reference in
            guard let surface = reference.value else { return true }
            return surface.contentQueue.isEmpty && surface.fifoBarrierSetNs == nil
        }
        for surface in liveTimedSurfaces() where !surface.contentQueue.isEmpty {
            scheduleContentLatch(for: surface)
        }
    }

    /// Arms the outputs showing `surface` for the latch its queue's head
    /// waits for: the next one, to clear its barrier, or the first whose
    /// frame aims at its timestamp.
    private func scheduleContentLatch(for surface: WlSurface) {
        guard let head = surface.contentQueue.first else { return }
        for display in displaysShowing(surface) {
            if head.constraints.waitsForBarrier, surface.fifoBarrierSetNs != nil {
                display.wake(atNanoseconds: display.now())
            } else if let timestamp = head.constraints.timestampNs {
                let lead =
                    Self.timestampSlack(refreshNs: display.clock.refreshNs)
                    &+ display.clock.leadNs
                display.wake(atNanoseconds: timestamp > lead ? timestamp - lead : 0)
            } else {
                display.wake(atNanoseconds: display.now())
            }
        }
    }
}
