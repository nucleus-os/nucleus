internal import CompositorServer

/// Finds when to say that an output can take the request it was blocked for.
///
/// The renderer and the display say that an output's binding can take work as
/// it happens, and the reply that it could not arrives on its own. Either can
/// come first, and the output becomes ready once, after the reply.
struct OutputReadiness {
    private struct Waiting {
        let request: FrameRequestID
        let generation: UInt64
        var isBlocked = false
        var isReady = false
    }

    /// The latest request of each output that has not shown it.
    private var waiting: [UInt64: Waiting] = [:]

    /// `request` goes to the binding `generation` of `outputID`.
    mutating func ask(_ request: FrameRequestID, of outputID: UInt64, generation: UInt64) {
        waiting[outputID] = Waiting(request: request, generation: generation)
    }

    /// The reply to `request` was given. Returns whether `outputID` can take
    /// it by now.
    mutating func reply(
        to request: FrameRequestID, of outputID: UInt64, blocked: Bool
    ) -> FrameRequestID? {
        guard waiting[outputID]?.request == request else { return nil }
        guard blocked else {
            waiting[outputID] = nil
            return nil
        }
        waiting[outputID]?.isBlocked = true
        return due(outputID)
    }

    /// The binding `generation` of `outputID` can take work it refused.
    /// Returns the request it was blocked for, unless none was or its reply is
    /// still to come.
    mutating func ready(_ outputID: UInt64, generation: UInt64) -> FrameRequestID? {
        guard waiting[outputID]?.generation == generation else { return nil }
        waiting[outputID]?.isReady = true
        return due(outputID)
    }

    /// `outputID` lost its binding, so nothing waits for it.
    mutating func forget(_ outputID: UInt64) { waiting[outputID] = nil }

    private mutating func due(_ outputID: UInt64) -> FrameRequestID? {
        guard let output = waiting[outputID], output.isBlocked, output.isReady else { return nil }
        waiting[outputID] = nil
        return output.request
    }
}
