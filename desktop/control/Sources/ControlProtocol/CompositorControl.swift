/// What the session sends the compositor over their control channel. Both
/// ends ship from the same build, so the channel carries the control
/// socket's own vocabulary and no version.
package enum CompositorControlInbound: Codable, Equatable, Sendable {
    /// A client's request, under the supervisor's identifier for it.
    case request(id: UInt64, ControlRequest)
    /// Stream events matching `watch` while any client watches; nil stops
    /// them. A newer subscription replaces the previous one.
    case subscribe(ControlWatch?)
    /// The client of the `record` request `id` closed its connection.
    case stopRecording(id: UInt64)
}

/// What the compositor sends the session.
package enum CompositorControlOutbound: Codable, Equatable, Sendable {
    /// The compositor is up: its version and the configuration it applied.
    case ready(version: String, appliedConfigurationGeneration: UInt64)
    /// The compositor applied the configuration generation.
    case configurationApplied(generation: UInt64)
    /// The session locked or unlocked. The compositor sends it before any
    /// client hears that the session is locked, so the supervisor starts a
    /// replacement for a compositor that dies as locked as it was.
    case sessionLocked(Bool)
    /// The compositor streams events for the subscription now: every event
    /// it sends after this one matches it.
    case subscribed(ControlWatch?)
    /// The answer to the request `id`. A `capture` response carries its
    /// pixels as the packet's one descriptor, and a `recording` its ring.
    case response(id: UInt64, ControlResponse)
    /// The recording the `record` request `id` started copied a frame.
    case recordedFrame(id: UInt64, ControlRecordedFrame)
    /// The recording the `record` request `id` started ended, and why.
    case recordingEnded(id: UInt64, ControlFailure)
    /// Events for the session's watchers, oldest first.
    case events([ControlEvent])
    /// The compositor could not send events without blocking and dropped
    /// them: every stream ends.
    case eventsLost
}
