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
    let callback: @MainActor (FrameTime) -> Void

    init(
        owner: View,
        request: FrameRequest,
        callback: @escaping @MainActor (FrameTime) -> Void
    ) {
        self.owner = owner
        self.ownerID = ObjectIdentifier(owner)
        self.request = request
        self.callback = callback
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
        uiContext.registerFrameCallback(owner: self, callback: callback)
    }
}

extension UIContext {
    func registerFrameCallback(
        owner: View,
        callback: @escaping @MainActor (FrameTime) -> Void
    ) -> FrameRequest {
        let request = FrameRequest(id: allocateAnimationID(), context: self)
        frameCallbackRecords[request.id] = FrameCallbackRecord(
            owner: owner,
            request: request,
            callback: callback)
        requestFrame()
        return request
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
            record.callback(time)
        }
    }
}
