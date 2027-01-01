internal import Layers

/// One frame of a scene: what it published, and the input that publication
/// shows.
package struct SceneFrame: Sendable, Equatable {
    package var published: PublishedScene
    /// When each input event the scene dispatched since its previous frame
    /// occurred, the earliest sample of a coalesced event standing for it.
    /// The first presentation showing this frame closes their latency.
    package var inputTimestampsNanoseconds: [UInt64]
}

extension WindowScene {
    /// The most input timestamps one frame carries; a burst beyond it keeps
    /// the earliest, which bound the frame's latency.
    package static let frameInputTimestampLimit = 64

    /// Install the host's frame request. The scene asks for a frame once,
    /// however many times work arrives before it: input held for the frame,
    /// a view's mutation or invalidation, a value animation or per-frame view
    /// callback, or a layer commit, each of which the frame publishes.
    package func setFrameRequestHandler(_ handler: @escaping @MainActor () -> Void) {
        guard activationState != .disconnected else { return }
        // Installing the handler can synchronously request a frame.
        visualContext.paceCommits { [weak self] in self?.uiContext.requestFrame() }
        uiContext.installFrameRequestHandler(handler, scene: self)
    }

    /// Receive one input event from the host.
    ///
    /// Continuous input (pointer and touch motion, scroll and gesture changes)
    /// waits for the scene's next frame and merges with the samples before it
    /// into one event. Discrete input (keys, buttons, touches beginning and
    /// ending, gesture phases) dispatches at once, after any input held before
    /// it, so the order the user made is the order views see. Continuous
    /// input arriving while no frame is requested dispatches at once: a scene
    /// with nothing to draw never holds input back waiting for a frame.
    @discardableResult
    package func receiveInput(_ event: Event) -> EventHandling {
        guard activationState != .disconnected else { return .notHandled }
        if event.isContinuous, uiContext.frameRequestPending,
            uiContext.frameRequestHandler != nil
        {
            if let last = heldInput.last, let merged = last.coalescing(event) {
                heldInput[heldInput.count - 1] = merged
            } else {
                heldInput.append(event)
            }
            return .handled
        }
        dispatchHeldInput()
        let result = dispatchRecordingTimestamp(event)
        handOverGestures()
        return result
    }

    /// Run one frame at `time`, in the order every host follows: the input
    /// held since the last frame; per-frame view callbacks; value animations;
    /// layout and display; and one publication carrying everything committed
    /// since the last frame. Work the frame itself produces asks for no other
    /// frame; animation work that remains asks for the next.
    package func runFrame(_ time: FrameTime) throws(UIError) -> SceneFrame {
        guard activationState != .disconnected, !uiContext.isRunningFrame else {
            throw .invalidArgument(detail: "cannot run a detached or nested scene frame")
        }
        uiContext.isRunningFrame = true
        let published: PublishedScene
        do {
            defer {
                uiContext.isRunningFrame = false
                uiContext.frameRequestPending = false
            }
            dispatchHeldInput()
            handOverGestures()
            guard activationState != .disconnected else {
                throw .invalidArgument(detail: "scene disconnected during input")
            }
            uiContext.advanceFrame(time)
            published = try publish()
            do {
                try visualContext.flushFrame()
            } catch {
                throw .invalidArgument(detail: "scene frame publication failed: \(error)")
            }
        }
        let timestamps = frameInputTimestamps
        frameInputTimestamps.removeAll(keepingCapacity: true)
        // Layout can start animation work or show a waiting view, so ask last.
        uiContext.requestRemainingFrames()
        return SceneFrame(published: published, inputTimestampsNanoseconds: timestamps)
    }

    private func dispatchHeldInput() {
        guard !heldInput.isEmpty else { return }
        let held = heldInput
        heldInput.removeAll(keepingCapacity: true)
        for event in held {
            dispatchRecordingTimestamp(event)
        }
    }

    @discardableResult
    private func dispatchRecordingTimestamp(_ event: Event) -> EventHandling {
        let occurred =
            event.coalescedEvents.first?.timestampNanoseconds
            ?? event.timestampNanoseconds
        if occurred != 0, frameInputTimestamps.count < Self.frameInputTimestampLimit {
            frameInputTimestamps.append(occurred)
        }
        return dispatchEvent(event)
    }
}
