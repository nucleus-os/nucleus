/// A scroll view whose content glides, bounces or eases to an offset.
final class MovingScrollView {
    weak var view: ScrollView?
    init(_ view: ScrollView) { self.view = view }
}

extension WindowScene {
    /// Bring content that moves without the UI up to the frame on the display,
    /// for a reader between frames. Returns whether any did move.
    package func catchUpWithDisplay() -> Bool {
        guard !uiContext.isRunningFrame, !uiContext.movingScrollViews.isEmpty else { return false }
        uiContext.catchUpScrollViews(to: uiContext.presentationNanoseconds)
        return true
    }
}

extension UIContext {
    /// Move `view` in every coming frame until its motion ends.
    func moveScrollView(_ view: ScrollView) {
        movingScrollViews[ObjectIdentifier(view)] = MovingScrollView(view)
        requestFrame()
    }

    /// The presentation time the display has come to.
    var presentationNanoseconds: UInt64 {
        let last = valueAnimationLastPresentationNanoseconds ?? 0
        guard let lastFrameInstant else { return last }
        return last + (max(clock.now, lastFrameInstant).rawValue - lastFrameInstant.rawValue)
    }

    /// When a scroll in motion next needs the UI, in presentation time. The
    /// renderer moves the content until then.
    var nextScrollWake: UInt64? {
        movingScrollViews.values.compactMap { $0.view?.nextMotionWake }.min()
    }

    /// Whether `time` is too close to wait for.
    func isNextFrame(_ time: UInt64) -> Bool {
        guard let last = valueAnimationLastPresentationNanoseconds else { return true }
        return time <= last + frameIntervalNanoseconds * 3 / 2
    }

    /// Ask for the frame that shows `time`. Any frame before then forgets the
    /// request, so whoever made it asks again after each one.
    package func requestFrame(at time: UInt64) {
        guard !isNextFrame(time), let last = valueAnimationLastPresentationNanoseconds,
            let lastFrameInstant
        else {
            requestFrame()
            return
        }
        guard frameRequestHandler != nil, !frameRequestPending,
            time < scheduledFrame?.time ?? .max
        else { return }
        scheduledFrame?.task.cancel()
        let deadline = lastFrameInstant.advanced(by: .nanoseconds(Int64(clamping: time - last)))
        scheduledFrame = (
            time,
            Task { [weak self, clock] in
                try? await clock.sleep(until: deadline)
                guard !Task.isCancelled, let self else { return }
                scheduledFrame = nil
                requestFrame()
            }
        )
    }

    func forgetScheduledFrame() {
        scheduledFrame?.task.cancel()
        scheduledFrame = nil
    }

    /// Bring content that moved while the UI slept to where it is at `time`.
    func catchUpScrollViews(to time: UInt64) {
        for id in movingScrollViews.keys.sorted() {
            movingScrollViews[id]?.view?.catchUp(to: time)
        }
    }

    func advanceScrollViews(to time: UInt64) {
        for id in movingScrollViews.keys.sorted() {
            guard let view = movingScrollViews[id]?.view else {
                movingScrollViews[id] = nil
                continue
            }
            view.advanceMotion(to: time)
        }
    }
}
