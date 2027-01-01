// Per-frame view callbacks. A view that renders continuously — a game, a
// video, an external producer pacing itself to the display — registers once and
// is called on every frame with the presentation that frame targets. Delivery
// rides `UIContext.advanceFrame`, so whatever host drives a context's frames
// (the display link on macOS, the surface's frame callback on Wayland) drives
// these callbacks at the same target, and a registration keeps that host
// producing frames until it is cancelled.

/// The presentation a frame targets, as the platform names it.
///
/// Times are nanoseconds on the host's monotonic presentation clock, the clock
/// that also times the context's value animations and the scene's layer
/// animations, so everything a frame samples agrees on when it shows.
public struct FrameTime: Sendable, Equatable {
    /// When the frame is expected to reach the display.
    public let targetPresentationNanoseconds: UInt64
    /// The platform's submission deadline, or `nil` when the host supplies only a target.
    public let deadlineNanoseconds: UInt64?
    /// The host's expected frame interval, or `nil` when unknown or variable.
    /// Use successive targets to measure elapsed time across skipped opportunities.
    public let refreshIntervalNanoseconds: UInt64?

    /// A frame targeting `targetPresentationNanoseconds`. The deadline defaults
    /// to the target itself, and the refresh interval to none.
    public init(
        targetPresentationNanoseconds: UInt64,
        deadlineNanoseconds: UInt64? = nil,
        refreshIntervalNanoseconds: UInt64? = nil
    ) {
        self.targetPresentationNanoseconds = targetPresentationNanoseconds
        self.deadlineNanoseconds = deadlineNanoseconds
        self.refreshIntervalNanoseconds = refreshIntervalNanoseconds
    }
}

/// A view's per-frame callback registration, returned by `View.requestFrames`.
///
/// Delivery continues until `cancel()` or until the registering view is
/// destroyed. Dropping this value does not cancel the registration.
@MainActor
public final class FrameRequest: ~Sendable {
    public private(set) var isCancelled = false
    private weak var context: UIContext?
    let id: UInt64

    init(id: UInt64, context: UIContext) {
        self.id = id
        self.context = context
    }

    /// Stop delivery. The callback is released and is not called again, even
    /// from a frame already being delivered.
    public func cancel() {
        guard !isCancelled else { return }
        context?.removeFrameCallback(id: id)
        markCancelled()
    }

    func markCancelled() {
        isCancelled = true
        context = nil
    }
}

@MainActor
final class FrameCallbackRecord: ~Sendable {
    weak var owner: View?
    let ownerID: ObjectIdentifier
    let request: FrameRequest
    let pausesWhileInvisible: Bool
    /// Whether delivery was withheld since the last callback.
    var paused = false
    let callback: @MainActor (FrameTime, _ resumed: Bool) -> Void

    init(
        owner: View,
        request: FrameRequest,
        pausesWhileInvisible: Bool,
        callback: @escaping @MainActor (FrameTime, _ resumed: Bool) -> Void
    ) {
        self.owner = owner
        self.ownerID = ObjectIdentifier(owner)
        self.request = request
        self.pausesWhileInvisible = pausesWhileInvisible
        self.callback = callback
    }

    /// Whether the next frame would reach the callback. Withheld delivery
    /// marks the record, so its callback learns that time went by.
    func isDeliverable() -> Bool {
        guard pausesWhileInvisible, let owner, !owner.isInVisibleWindow else { return true }
        paused = true
        return false
    }
}

extension View {
    /// Call `callback` on every frame with the presentation it targets, until
    /// the returned request is cancelled or this view is destroyed.
    ///
    /// The callback runs on the main actor after the frame's input and before
    /// its value animations, layout, and publication, so state it changes
    /// appears in that same frame. The context holds the callback until cancellation;
    /// capture the view weakly to let it be destroyed while registered.
    @discardableResult
    public func requestFrames(
        _ callback: @escaping @MainActor (FrameTime) -> Void
    ) -> FrameRequest {
        uiContext.registerFrameCallback(owner: self, pausesWhileInvisible: false) { time, _ in
            callback(time)
        }
    }

    /// Call `callback` on every frame this view can appear in. While the view
    /// is outside a visible window, or it or an ancestor is hidden, the
    /// registration stays and keeps no host producing frames. The change that
    /// shows the view asks for a frame itself. `resumed` marks the first
    /// callback after such a pause.
    package func requestFramesWhileVisible(
        _ callback: @escaping @MainActor (FrameTime, _ resumed: Bool) -> Void
    ) -> FrameRequest {
        uiContext.registerFrameCallback(
            owner: self, pausesWhileInvisible: true, callback: callback)
    }

    /// Whether this view and its ancestors are shown in a visible window.
    var isInVisibleWindow: Bool {
        var node: View? = self
        while let current = node {
            if current.isHidden { return false }
            if let window = current.parentWindow { return window.isVisible }
            node = current.superview
        }
        return false
    }
}

extension UIContext {
    func registerFrameCallback(
        owner: View,
        pausesWhileInvisible: Bool,
        callback: @escaping @MainActor (FrameTime, _ resumed: Bool) -> Void
    ) -> FrameRequest {
        let request = FrameRequest(id: allocateAnimationID(), context: self)
        let record = FrameCallbackRecord(
            owner: owner,
            request: request,
            pausesWhileInvisible: pausesWhileInvisible,
            callback: callback)
        frameCallbackRecords[request.id] = record
        if record.isDeliverable() { requestFrame() }
        return request
    }

    /// Whether a value animation, a scroll someone follows, a deliverable
    /// callback or content to prepare needs the next frame. Visits every
    /// record, since each one withheld must be marked.
    var needsAnotherFrame: Bool {
        var deliverable = false
        for record in frameCallbackRecords.values where record.isDeliverable() {
            deliverable = true
        }
        return deliverable || !valueAnimationRecords.isEmpty
            || nextScrollWake.map(isNextFrame) == true
            || needsPreparation || !timedGestures.isEmpty
    }

    /// Ask for the frame that remaining work needs, now or when it is due.
    func requestRemainingFrames() {
        if needsAnotherFrame {
            requestFrame()
        } else if let wake = nextScrollWake {
            requestFrame(at: wake)
        }
    }

    func removeFrameCallback(id: UInt64) {
        frameCallbackRecords[id] = nil
    }

    /// Cancel every registration `owner` made. Views call this as they are
    /// destroyed, so a dead view never holds the host's frame demand open.
    func cancelFrameCallbacks(owner: View) {
        guard !frameCallbackRecords.isEmpty else { return }
        let ownerID = ObjectIdentifier(owner)
        let ids = frameCallbackRecords.compactMap { id, record in
            record.ownerID == ownerID ? id : nil
        }
        for id in ids {
            frameCallbackRecords.removeValue(forKey: id)?.request.markCancelled()
        }
    }

    /// Deliver one frame to every registration that existed when delivery
    /// began, in registration order.
    func deliverFrameCallbacks(_ time: FrameTime) {
        for id in frameCallbackRecords.keys.sorted() {
            guard let record = frameCallbackRecords[id] else { continue }
            guard record.owner != nil else {
                frameCallbackRecords[id] = nil
                record.request.markCancelled()
                continue
            }
            guard record.isDeliverable() else { continue }
            let resumed = record.paused
            record.paused = false
            record.callback(time, resumed)
        }
    }
}
