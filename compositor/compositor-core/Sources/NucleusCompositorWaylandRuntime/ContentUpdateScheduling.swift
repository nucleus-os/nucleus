// When queued content updates apply. A `wp_fifo_v1` barrier and a
// `wp_commit_timer_v1` timestamp hold a surface's updates in its queue; this
// releases them at output latches, and on a timer while the surface is shown
// nowhere. A window's commit answering the configure a waiting layout
// transaction sent is held too, until the latch that applies the
// transaction, so the content for a new size shows with the new frame.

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
    func contentClockNow() -> UInt64 { model.server.layout.now() }

    /// The outputs whose frames show `surface`'s window.
    func displaysShowing(_ surface: WlSurface) -> [Display] {
        guard let feeder else { return [] }
        let root = rootSurface(of: surface).objectId
        return model.server.layout.displays.filter {
            feeder.shownRootSurfaceIDs(outputID: $0.id).contains(root)
        }
    }

    /// Whether `update` may apply now: at `latch`, or between latches when
    /// nil.
    ///
    /// An update whose buffers are still being rendered is not ready.
    /// An update waiting for the barrier is not ready while it is set. A
    /// timestamped update is ready once a frame of an output showing the
    /// surface aims at or after its timestamp: the frame composing at
    /// `latch`, or between latches the next frame the output can make. A
    /// surface shown nowhere has no frame to aim at, and its timestamp is
    /// ready when the time comes.
    func contentUpdateIsReady(
        _ update: SurfaceTransaction, of surface: WlSurface, at latch: ContentLatch?
    ) -> Bool {
        guard update.buffersAreReady else { return false }
        if let answer = layoutAnswer(update, of: surface) {
            guard let latch else { return false }
            guard
                model.transactions.appliesHeldAnswer(
                    answer.window, ackedSerial: answer.ackedSerial, x11Size: answer.x11Size,
                    nowNs: latch.nowNs, held: holdsLayoutAnswer)
            else { return false }
        }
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

    /// What a held commit answers: its window, and the configure it
    /// acknowledges or the size an Xwayland window commits at.
    struct LayoutAnswer {
        let window: WindowID
        let ackedSerial: UInt32?
        let x11Size: (UInt32, UInt32)?
    }

    /// The waiting layout transaction `update` answers, if any: a toplevel's
    /// commit acknowledging the configure the transaction sent, or an
    /// Xwayland window's buffer at the size it asked the X client for.
    func layoutAnswer(_ update: SurfaceTransaction, of surface: WlSurface) -> LayoutAnswer? {
        guard let window = model.server.windows.window(bySurfaceObjectId: surface.objectId)
        else { return nil }
        let answer: LayoutAnswer
        if let serial = update.roleState.acknowledgedConfigureSerial {
            answer = LayoutAnswer(window: window.id, ackedSerial: serial, x11Size: nil)
        } else if window.source == .xwayland, update.bufferAttached, update.buffer != nil {
            let size = surface.logicalSize(after: update)
            answer = LayoutAnswer(
                window: window.id, ackedSerial: nil,
                x11Size: (
                    UInt32(max(1, size.width.rounded())), UInt32(max(1, size.height.rounded()))
                ))
        } else {
            return nil
        }
        guard
            model.transactions.answersWaitingEntry(
                answer.window, ackedSerial: answer.ackedSerial, x11Size: answer.x11Size)
        else { return nil }
        return answer
    }

    /// Whether `windowID`'s surface holds a commit answering its layout
    /// transaction.
    private func holdsLayoutAnswer(_ windowID: WindowID) -> Bool {
        guard let window = model.server.window(id: windowID),
            let surface = surface(id: window.surfaceObjectId)
        else { return false }
        return surface.contentQueue.contains { layoutAnswer($0, of: surface) != nil }
    }

    /// Follows `surface` until its queue empties and its barrier clears; the
    /// loop arms the latch it waits for before it next sleeps.
    func trackTimedSurface(_ surface: WlSurface) {
        if !timedSurfaces.contains(where: { $0.value === surface }) {
            timedSurfaces.append(WeakReference(surface))
        }
    }

    /// Arms every output for the latches content and layout state want: each
    /// queued update's, and the waiting transactions' timeouts. The loop calls
    /// this before it chooses how long to sleep, so nothing that wants a latch
    /// depends on the event that produced it arming one.
    func armLatches() {
        for surface in liveTimedSurfaces() where !surface.contentQueue.isEmpty {
            armLatch(for: surface)
        }
        if let deadline = model.transactions.nextDeadlineNs {
            for display in model.server.layout.displays { display.wake(atNanoseconds: deadline) }
        }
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
    /// second, and every surface applies what is ready, so a client's queue
    /// progresses while no output shows it and an update applies once its
    /// buffers finish rendering.
    func serviceContentUpdates(nowNs: UInt64) {
        for surface in liveTimedSurfaces() {
            if displaysShowing(surface).isEmpty, let setNs = surface.fifoBarrierSetNs,
                nowNs >= setNs &+ Self.hiddenBarrierIntervalNs
            {
                surface.fifoBarrierSetNs = nil
            }
            surface.applyReadyContentUpdates(at: nil)
        }
        settleTimedSurfaces()
    }

    /// The descriptors that turn readable when a queued update's buffers
    /// finish rendering: each queue head's that content servicing has not
    /// yet seen ready. The loop wakes on them and services content updates.
    ///
    /// Nothing here asks whether a buffer is ready. Readiness is observed
    /// only where it is acted on, in servicing and at a latch, so a buffer
    /// that turns ready at any moment before the loop sleeps still wakes it.
    var bufferReadinessDescriptors: [Int32] {
        liveTimedSurfaces().flatMap { surface -> [Int32] in
            guard let head = surface.contentQueue.first else { return [] }
            return head.subtree.compactMap { $0.readiness?.pendingDescriptor }
        }
    }

    /// When a surface shown nowhere next has an update to release, if one
    /// does.
    var nextContentDeadlineNs: UInt64? {
        liveTimedSurfaces().compactMap { surface -> UInt64? in
            guard let head = surface.contentQueue.first,
                !head.awaitsBuffers,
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

    /// Stops following surfaces with nothing queued and no barrier.
    private func settleTimedSurfaces() {
        timedSurfaces.removeAll { reference in
            guard let surface = reference.value else { return true }
            return surface.contentQueue.isEmpty && surface.fifoBarrierSetNs == nil
        }
    }

    /// Arms the outputs showing `surface` for the latch its queue's head
    /// waits for: the next one, to clear its barrier, or the first whose
    /// frame aims at its timestamp.
    private func armLatch(for surface: WlSurface) {
        // An update waiting for its buffers wakes the loop through their
        // descriptors, not a latch: servicing sees them ready and applies
        // the update or leaves it for the latch armed here next.
        guard let head = surface.contentQueue.first, !head.awaitsBuffers else { return }
        // A held answer waits for the latch that applies its transaction: the
        // next one once every window of it has answered, or the timeout's.
        if let answer = layoutAnswer(head, of: surface) {
            if model.transactions.appliesHeldAnswer(
                answer.window, ackedSerial: answer.ackedSerial, x11Size: answer.x11Size,
                nowNs: contentClockNow(), held: holdsLayoutAnswer)
            {
                for display in model.server.layout.displays {
                    display.wake(atNanoseconds: display.now())
                }
            }
            return
        }
        for display in displaysShowing(surface) {
            if head.constraints.waitsForBarrier, surface.fifoBarrierSetNs != nil {
                display.wake(atNanoseconds: display.now())
            } else if let timestamp = head.constraints.timestampNs {
                // Invert the clock's target selection. The extra time a
                // costly frame can use after selection must not make an
                // earlier vblank eligible for this timestamp.
                let lead =
                    Self.timestampSlack(refreshNs: display.clock.refreshNs)
                    &+ display.clock.targetLeadNs
                display.wake(atNanoseconds: timestamp > lead ? timestamp - lead : 0)
            } else {
                display.wake(atNanoseconds: display.now())
            }
        }
    }
}
