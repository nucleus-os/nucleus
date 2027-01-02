extension JavaScriptRuntime {
    /// Creates a runtime whose event loop is the main actor's.
    ///
    /// Each queued task is one main-actor job, so native work on the main
    /// actor takes its turn between tasks. `requestFrame` asks the host for a
    /// frame; the host answers with ``deliverFrame(at:)`` from a frame
    /// callback of the window the runtime draws in.
    ///
    /// The runtime belongs to the thread that creates it, so the main actor
    /// must stay on the main thread. On Linux that takes the process's main
    /// run loop: under `dispatchMain()` workers drain the main actor, and
    /// the runtime aborts when another thread uses it.
    @MainActor
    package static func main(
        classes: JavaScriptClasses, requestFrame: @escaping @MainActor () -> Void
    ) -> JavaScriptRuntime {
        let loop = MainActorLoop(requestFrame: requestFrame)
        let runtime = JavaScriptRuntime(
            classes: classes,
            driver: Driver(
                now: { loop.now },
                taskQueued: { Task { @MainActor in loop.runTask() } },
                timersChanged: { MainActor.assumeIsolated { loop.timersChanged() } },
                frameRequested: { MainActor.assumeIsolated { loop.requestFrame() } }))
        loop.runtime = runtime
        return runtime
    }
}

/// Drives one runtime from the main actor. The runtime's loop holds it.
@MainActor
private final class MainActorLoop {
    weak var runtime: JavaScriptRuntime?
    let requestFrame: @MainActor () -> Void

    /// Timers and sleep share one clock, which stops while the machine
    /// sleeps.
    private nonisolated let origin = SuspendingClock.now
    private var sleeper: Task<Void, Never>?

    init(requestFrame: @escaping @MainActor () -> Void) {
        self.requestFrame = requestFrame
    }

    isolated deinit {
        sleeper?.cancel()
    }

    nonisolated var now: UInt64 {
        let elapsed = (SuspendingClock.now - origin).components
        return UInt64(elapsed.seconds) * 1_000_000_000 + UInt64(elapsed.attoseconds / 1_000_000_000)
    }

    func runTask() {
        runtime?.runTask()
    }

    /// Sleeps until the earliest timer is due, then queues what came due.
    /// Queuing changes the earliest timer, which starts the next sleep.
    func timersChanged() {
        sleeper?.cancel()
        sleeper = nil
        guard let deadline = runtime?.nextTimerDeadline else { return }
        let due = origin.advanced(by: .nanoseconds(Int64(clamping: deadline)))
        sleeper = Task { [weak self] in
            guard (try? await Task.sleep(until: due, clock: .suspending)) != nil else { return }
            self?.runtime?.fireTimers()
        }
    }
}
