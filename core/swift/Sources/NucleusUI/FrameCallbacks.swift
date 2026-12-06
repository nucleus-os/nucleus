// Per-frame view callbacks. A view that renders continuously — a game, a
// video, an external producer pacing itself to the display — registers once and
// is called on every presented frame with that frame's predicted presentation
// time. Delivery rides `UIContext.advanceAnimations`, so whatever host drives a
// context's animations (the AppKit display link, the shell's frame loop) drives
// these callbacks at the same timestamp, and a registration keeps that host
// producing frames until it is cancelled.

/// One presented frame, as the host predicts it.
public struct FrameTime: Sendable, Equatable {
    /// When the frame is predicted to reach the display, in nanoseconds on the
    /// host's monotonic presentation clock — the clock that also times the
    /// context's value animations.
    public let predictedPresentationNanoseconds: UInt64

    public init(predictedPresentationNanoseconds: UInt64) {
        self.predictedPresentationNanoseconds = predictedPresentationNanoseconds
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
    /// Call `callback` on every presented frame with the frame's predicted
    /// presentation time, until the returned request is cancelled or this view
    /// is destroyed.
    ///
    /// The callback runs on the main actor while the host samples animations,
    /// before the frame's scene is published, so state it changes appears in
    /// that same frame. The context holds the callback until cancellation;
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
        requestValueAnimationFrame()
        return request
    }

    func removeFrameCallback(id: UInt64) {
        frameCallbackRecords[id] = nil
    }

    /// Cancel every registration `owner` made. Views call this as they are
    /// destroyed, so a dead view never holds the host's frame demand open.
    func cancelFrameCallbacks(owner: View) {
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
