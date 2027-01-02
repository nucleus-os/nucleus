internal import JavaScriptExecutionCxx
internal import CxxStdlib

/// The error a script threw.
package struct JavaScriptError: Error, Equatable, Sendable {
    /// The error's message.
    package var message: String
    /// Where the error was thrown, as JavaScript reports it. Empty for a
    /// value that carries no stack.
    package var stack: String
}

/// The Nitro classes a runtime's scripts create by name.
///
/// A runtime reaches no class its host left out.
package struct JavaScriptClasses {
    fileprivate var table = bitmeadow.javascript.ClassTable()

    /// No classes beside Nitro's own.
    package init() {}

    /// Adds a Nitro module's classes: the table its generated
    /// `getHybridClasses()` returns.
    package mutating func register(_ module: bitmeadow.javascript.ClassTable) {
        bitmeadow.javascript.append(&table, module)
    }
}

/// One Hermes runtime with Nitro installed, and its event loop.
///
/// The thread that creates a runtime owns it. Every member runs on that
/// thread, and the process ends when one is called from another.
///
/// The owner drives the loop as the HTML event loop runs: it runs one queued
/// task at a time, queues the timers that came due, and delivers a frame's
/// animation frame callbacks when its host presents one. The microtasks a
/// task, a callback or a script left run before the next. ``main(classes:requestFrame:)``
/// creates the runtime the main actor drives.
///
/// Closing a runtime drops the work still waiting. Releasing one closes it.
package final class JavaScriptRuntime {
    /// What a runtime asks of the thread that drives it.
    package struct Driver {
        /// Reads the clock timers run against, in nanoseconds. It never goes
        /// back.
        package var now: () -> UInt64
        /// A task joined the queue. Called from any thread, once for each
        /// task, and again for each task the owner tried to run while
        /// JavaScript was running.
        package var taskQueued: @Sendable () -> Void
        /// The earliest timer changed.
        package var timersChanged: () -> Void
        /// The first animation frame callback of a frame is waiting.
        package var frameRequested: () -> Void

        package init(
            now: @escaping () -> UInt64,
            taskQueued: @escaping @Sendable () -> Void = {},
            timersChanged: @escaping () -> Void = {},
            frameRequested: @escaping () -> Void = {}
        ) {
            self.now = now
            self.taskQueued = taskQueued
            self.timersChanged = timersChanged
            self.frameRequested = frameRequested
        }
    }

    /// The runtime, for native code that installs into it.
    package let native: bitmeadow.javascript.Runtime

    /// Creates a runtime the calling thread owns and drives.
    package init(classes: JavaScriptClasses, driver: Driver) {
        // Each `std::function` owns the closure it is made from, here and
        // below, and the loop holds it until it has run or the runtime closes.
        native = unsafe bitmeadow.javascript.Runtime(
            bitmeadow.javascript.makeClassRegistry(classes.table),
            bitmeadow.javascript.Driver(
                now: .init(driver.now),
                taskQueued: .init(driver.taskQueued),
                timersChanged: .init(driver.timersChanged),
                frameRequested: .init(driver.frameRequested)))
    }

    deinit {
        native.close()
    }

    /// Ends the runtime. It takes no more work and drops the tasks, timers
    /// and animation frame callbacks still waiting. Closing twice does
    /// nothing.
    package func close() {
        native.close()
    }

    /// Runs a script and then the microtasks it left. Returns its completion
    /// value as a string.
    package func evaluate(_ source: String, sourceURL: String) throws(JavaScriptError) -> String {
        let evaluation = native.evaluate(std.string(source), std.string(sourceURL))
        guard !evaluation.threw else {
            throw JavaScriptError(
                message: String(evaluation.value), stack: String(evaluation.stack))
        }
        return String(evaluation.value)
    }

    /// Queues a task. A closed runtime drops it.
    package func enqueue(_ task: @escaping () -> Void) {
        _ = unsafe native.post(.init(task))
    }

    /// Whether a task is queued.
    package var hasQueuedTasks: Bool { native.hasTasks() }

    /// Runs the oldest queued task and then the microtasks it left. Returns
    /// false when none ran: none is queued, or JavaScript is running and the
    /// driver hears of the task again once it returned.
    @discardableResult
    package func runTask() -> Bool {
        native.runTask()
    }

    /// Runs `callback` as a task once `delay` nanoseconds have passed, and
    /// then every `delay` nanoseconds if it repeats. Timers due at the same
    /// time run in the order they were set. Returns the timer's name.
    package func setTimer(
        after delay: UInt64, repeats: Bool = false, _ callback: @escaping () -> Void
    ) -> UInt64 {
        unsafe native.setTimer(delay, repeats, .init(callback))
    }

    /// Cancels a timer, including one whose task is queued. An unknown name
    /// does nothing.
    package func clearTimer(_ timer: UInt64) {
        native.clearTimer(timer)
    }

    /// Queues a task for each timer that is due.
    package func fireTimers() {
        native.fireTimers()
    }

    /// When the earliest waiting timer is due, on the driver's clock.
    package var nextTimerDeadline: UInt64? {
        let deadline = native.nextTimer()
        return deadline.armed ? deadline.time : nil
    }

    /// Runs `callback` in the next frame delivered, with that frame's time.
    /// Returns the request's name.
    package func requestFrame(_ callback: @escaping (UInt64) -> Void) -> UInt64 {
        unsafe native.requestFrame(.init(callback))
    }

    /// Cancels a frame request, including one of the frame being delivered.
    /// An unknown name does nothing.
    package func cancelFrame(_ request: UInt64) {
        native.cancelFrame(request)
    }

    /// Runs the callbacks requested before this frame, in the order they were
    /// requested, each followed by the microtasks it left. A callback
    /// requested during the frame waits for the next.
    package func deliverFrame(at time: UInt64) {
        native.runFrame(time)
    }
}
