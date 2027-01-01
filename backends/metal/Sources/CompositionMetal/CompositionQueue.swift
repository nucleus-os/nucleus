internal import Dispatch
package import Metal
internal import BitmeadowSynchronization

/// A drawable its window has given to a frame. The commit presents it unless
/// `presents` is false, and then the window does once the commit has signaled
/// it. `completed` is called once, on a thread of Metal's, with the successful
/// commit's feedback or nil on failure.
package typealias PresentedFrame = (
    drawable: any MTLDrawable, presents: Bool, completed: CompositionCompletion
)

package typealias CompositionCompletion = @Sendable ((any MTL4CommitFeedback)?) -> Void

/// The Metal 4 queue that composes every window of a device and presents what
/// it composed. Graphite paints on a queue of its own, so events order the two.
///
/// One serial owner, on the host's rendering thread. Metal reports what became
/// of a commit on a thread of its own.
package final class CompositionQueue {
    /// A value of an event that work on another queue of the device reaches.
    package typealias Point = (event: any MTLSharedEvent, value: UInt64)

    private struct State {
        var hasFailed = false
        var pending: [UInt64: CompositionCompletion] = [:]
    }

    package let device: any MTLDevice
    /// Commit through `commit` alone, which alone can tell when work is done.
    package let commands: any MTL4CommandQueue
    private let timeline: any MTLSharedEvent
    private var committed: UInt64 = 0
    private let state = Lock(State())
    private let unreported = DispatchGroup()

    package init?(device: any MTLDevice) {
        guard let commands = device.makeMTL4CommandQueue(),
            let timeline = device.makeSharedEvent()
        else { return nil }
        self.device = device
        self.commands = commands
        self.timeline = timeline
    }

    /// Reached once the GPU is done with everything committed so far.
    package var end: Point { (timeline, committed) }

    /// The GPU stopped a commit. The queue runs nothing more, and its owner
    /// replaces it.
    package var hasFailed: Bool { state.withLock { $0.hasFailed } }

    /// Run `command` after `waits`, and then show `frame` or leave it signaled
    /// for its window to show. Nothing here can
    /// fail or be taken back. `done` holds what the commands use until it is
    /// called, because they retain nothing themselves.
    func commit(
        _ command: any MTL4CommandBuffer, after waits: [Point], showing frame: PresentedFrame?,
        done: @escaping CompositionCompletion
    ) {
        let value = committed + 1
        let isAccepted = state.withLock {
            guard !$0.hasFailed else { return false }
            $0.pending[value] = done
            return true
        }
        guard isAccepted else { return done(nil) }
        committed = value
        unreported.enter()

        for wait in waits { commands.waitForEvent(wait.event, value: wait.value) }
        if let frame { commands.waitForDrawable(frame.drawable) }
        let options = MTL4CommitOptions()
        options.addFeedbackHandler { [state, timeline, unreported] feedback in
            guard feedback.error != nil else {
                if let done = state.withLock({ $0.pending.removeValue(forKey: value) }) {
                    done(feedback)
                    unreported.leave()
                }
                return
            }
            // Nothing after a failure runs, signals or reports. Answer for all
            // of it, and let go of whoever waits for the timeline.
            let lost = state.withLock { state in
                state.hasFailed = true
                defer { state.pending.removeAll() }
                return state.pending.sorted { $0.key < $1.key }
            }
            if let last = lost.last?.key, timeline.signaledValue < last {
                timeline.signaledValue = last
            }
            for (_, done) in lost {
                done(nil)
                unreported.leave()
            }
        }
        commands.commit([command], options: options)
        if let frame {
            commands.signalDrawable(frame.drawable)
            if frame.presents { frame.drawable.present() }
        }
        commands.signalEvent(timeline, value: value)
    }

    /// Wait up to `milliseconds` until Metal has told what became of everything
    /// committed so far, and whoever asked has heard.
    package func isIdle(within milliseconds: Int) -> Bool {
        unreported.wait(timeout: .now() + .milliseconds(milliseconds)) == .success
    }
}
