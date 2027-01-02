import JavaScriptExecution
import Synchronization
import Testing

private let millisecond: UInt64 = 1_000_000

/// A count any thread adds to.
private final class Counter: Sendable {
    private let value = Atomic<Int>(0)

    var count: Int { value.load(ordering: .relaxed) }

    func increment() {
        value.add(1, ordering: .relaxed)
    }
}

/// A runtime the test drives, on a clock the test steps.
private final class Driven {
    var now: UInt64 = 0
    let taskSignals = Counter()
    var timerSignals = 0
    var frameSignals = 0
    private(set) var runtime: JavaScriptRuntime!

    init() throws {
        runtime = JavaScriptRuntime(
            classes: JavaScriptClasses(),
            driver: .init(
                now: { [unowned self] in now },
                taskQueued: { [taskSignals] in taskSignals.increment() },
                timersChanged: { [unowned self] in timerSignals += 1 },
                frameRequested: { [unowned self] in frameSignals += 1 }))
        try run("globalThis.log = []")
    }

    deinit {
        // The work still waiting holds this object.
        runtime.close()
    }

    @discardableResult
    func run(_ script: String) throws -> String {
        try runtime.evaluate(script, sourceURL: "test.js")
    }

    /// Notes `entry` and leaves a microtask that notes `entry` again.
    func note(_ entry: String) {
        _ = try? run("log.push('\(entry)'); Promise.resolve().then(() => log.push('\(entry)+'))")
    }

    /// Steps the clock and queues what came due.
    func advance(to time: UInt64) {
        now = time
        runtime.fireTimers()
    }

    func runTasks() {
        while runtime.runTask() {}
    }

    var log: String {
        get throws { try run("log.join(' ')") }
    }
}

/// Counts once when the last closure that holds it goes.
private final class Held {
    let released: Counter

    init(_ released: Counter) {
        self.released = released
    }

    deinit {
        released.increment()
    }
}

@Suite
struct JavaScriptRuntimeTests {
    @Test
    func aScriptReturnsItsValueAfterNitroIsInstalled() throws {
        let driven = try Driven()
        #expect(try driven.run("1 + 2") == "3")
        #expect(try driven.run("typeof NitroModulesProxy") == "object")
    }

    @Test
    func aScriptsMicrotasksRunBeforeItReturns() throws {
        let driven = try Driven()
        try driven.run("Promise.resolve().then(() => log.push('microtask')); log.push('script')")
        #expect(try driven.log == "script microtask")
    }

    @Test
    func aScriptsErrorCarriesItsMessageAndStack() throws {
        let driven = try Driven()
        let error = #expect(throws: JavaScriptError.self) {
            try driven.run("function thrower() { throw new Error('refused') }\nthrower()")
        }
        #expect(error?.message == "refused")
        #expect(error?.stack.contains("thrower") == true)
    }

    @Test
    func aTasksMicrotasksRunBeforeTheNextTask() throws {
        let driven = try Driven()
        driven.runtime.enqueue { driven.note("first") }
        driven.runtime.enqueue { driven.note("second") }
        #expect(driven.taskSignals.count == 2)
        #expect(try driven.log == "")

        #expect(driven.runtime.runTask())
        #expect(try driven.log == "first first+")
        #expect(driven.runtime.runTask())
        #expect(try driven.log == "first first+ second second+")
        #expect(!driven.runtime.runTask())
    }

    @Test
    func aMicrotaskThatThrowsDoesNotStopTheRest() throws {
        let driven = try Driven()
        try driven.run(
            """
            Promise.resolve().then(() => { log.push('before'); throw new Error('refused') })
            queueMicrotask(() => { throw new Error('refused') })
            Promise.resolve().then(() => log.push('after'))
            """)
        #expect(try driven.log == "before after")
    }

    @Test
    func timersRunInOrderOfDeadlineThenOfSetting() throws {
        let driven = try Driven()
        _ = driven.runtime.setTimer(after: 20 * millisecond) { driven.note("late") }
        _ = driven.runtime.setTimer(after: 10 * millisecond) { driven.note("early") }
        _ = driven.runtime.setTimer(after: 10 * millisecond) { driven.note("early-again") }
        #expect(driven.runtime.nextTimerDeadline == 10 * millisecond)

        driven.advance(to: 10 * millisecond - 1)
        #expect(!driven.runtime.hasQueuedTasks)

        driven.advance(to: 10 * millisecond)
        #expect(driven.runtime.nextTimerDeadline == 20 * millisecond)
        driven.runTasks()
        #expect(try driven.log == "early early+ early-again early-again+")

        driven.advance(to: 50 * millisecond)
        driven.runTasks()
        #expect(try driven.log == "early early+ early-again early-again+ late late+")
        #expect(driven.runtime.nextTimerDeadline == nil)
    }

    @Test
    func aTimerThatCameDueRunsBehindTheTasksAlreadyQueued() throws {
        let driven = try Driven()
        _ = driven.runtime.setTimer(after: millisecond) { driven.note("timer") }
        driven.runtime.enqueue { driven.note("before") }
        driven.advance(to: millisecond)
        driven.runtime.enqueue { driven.note("after") }
        driven.runTasks()
        #expect(try driven.log == "before before+ timer timer+ after after+")
    }

    @Test
    func aTimerTellsItsDriverOnlyWhenTheEarliestChanges() throws {
        let driven = try Driven()
        let late = driven.runtime.setTimer(after: 20 * millisecond) {}
        #expect(driven.timerSignals == 1)
        let early = driven.runtime.setTimer(after: 10 * millisecond) {}
        #expect(driven.timerSignals == 2)
        _ = driven.runtime.setTimer(after: 15 * millisecond) {}
        #expect(driven.timerSignals == 2)

        driven.runtime.clearTimer(late)
        #expect(driven.timerSignals == 2)
        driven.runtime.clearTimer(early)
        #expect(driven.timerSignals == 3)
        #expect(driven.runtime.nextTimerDeadline == 15 * millisecond)
    }

    @Test
    func aClearedTimerNeverRuns() throws {
        let driven = try Driven()
        let waiting = driven.runtime.setTimer(after: millisecond) {
            driven.note("cleared while waiting")
        }
        driven.runtime.clearTimer(waiting)

        let queued = driven.runtime.setTimer(after: millisecond) {
            driven.note("cleared while queued")
        }
        var sibling: UInt64 = 0
        _ = driven.runtime.setTimer(after: millisecond) {
            driven.note("clears its sibling")
            driven.runtime.clearTimer(sibling)
        }
        sibling = driven.runtime.setTimer(after: millisecond) {
            driven.note("cleared by its sibling")
        }
        driven.advance(to: millisecond)
        driven.runtime.clearTimer(queued)
        driven.runtime.clearTimer(.max)
        driven.runTasks()
        #expect(try driven.log == "clears its sibling clears its sibling+")
    }

    @Test
    func aRepeatingTimerKeepsItsPeriodAndStopsWhenCleared() throws {
        let driven = try Driven()
        var runs = 0
        var timer: UInt64 = 0
        timer = driven.runtime.setTimer(after: 10 * millisecond, repeats: true) {
            runs += 1
            if runs == 4 { driven.runtime.clearTimer(timer) }
        }

        driven.advance(to: 12 * millisecond)
        driven.runTasks()
        #expect(runs == 1)
        #expect(driven.runtime.nextTimerDeadline == 20 * millisecond)

        // A late run is one run, and the next is never due in the past.
        driven.advance(to: 47 * millisecond)
        driven.runTasks()
        #expect(runs == 2)
        #expect(driven.runtime.nextTimerDeadline == 47 * millisecond)

        driven.advance(to: 47 * millisecond)
        driven.runTasks()
        #expect(runs == 3)
        #expect(driven.runtime.nextTimerDeadline == 57 * millisecond)

        driven.advance(to: 57 * millisecond)
        driven.runTasks()
        #expect(runs == 4)
        #expect(driven.runtime.nextTimerDeadline == nil)
    }

    @Test
    func aFramesCallbacksRunInTheOrderRequestedWithTheirMicrotasks() throws {
        let driven = try Driven()
        var times: [UInt64] = []
        _ = driven.runtime.requestFrame { time in
            times.append(time)
            driven.note("first")
            _ = driven.runtime.requestFrame { time in
                times.append(time)
                driven.note("next frame")
            }
        }
        _ = driven.runtime.requestFrame { time in
            times.append(time)
            driven.note("second")
        }
        #expect(driven.frameSignals == 1)

        driven.runtime.deliverFrame(at: 7)
        #expect(try driven.log == "first first+ second second+")
        #expect(driven.frameSignals == 2)

        driven.runtime.deliverFrame(at: 9)
        #expect(try driven.log == "first first+ second second+ next frame next frame+")
        #expect(times == [7, 7, 9])

        driven.runtime.deliverFrame(at: 11)
        #expect(times == [7, 7, 9])
    }

    @Test
    func aFrameRequestCancelledDuringItsFrameDoesNotRun() throws {
        let driven = try Driven()
        var later: UInt64 = 0
        _ = driven.runtime.requestFrame { _ in
            driven.note("cancels the later request")
            driven.runtime.cancelFrame(later)
        }
        later = driven.runtime.requestFrame { _ in driven.note("cancelled during its frame") }
        let earlier = driven.runtime.requestFrame { _ in driven.note("cancelled before its frame") }
        driven.runtime.cancelFrame(earlier)

        driven.runtime.deliverFrame(at: 1)
        #expect(try driven.log == "cancels the later request cancels the later request+")
    }

    @Test
    func aTaskWaitsForRunningJavaScriptToReturn() throws {
        let driven = try Driven()
        var ranInside: Bool?
        driven.runtime.enqueue {
            driven.note("outer")
            // A driver that runs from a nested loop tries the next task here.
            ranInside = driven.runtime.runTask()
        }
        driven.runtime.enqueue { driven.note("inner") }
        #expect(driven.taskSignals.count == 2)

        #expect(driven.runtime.runTask())
        #expect(ranInside == false)
        #expect(try driven.log == "outer outer+")
        // The driver hears of the task it could not run.
        #expect(driven.taskSignals.count == 3)

        #expect(driven.runtime.runTask())
        #expect(try driven.log == "outer outer+ inner inner+")
    }

    @Test
    func closingDropsTheWorkStillWaiting() throws {
        let driven = try Driven()
        let released = Counter()
        var ran = 0
        do {
            let held = Held(released)
            driven.runtime.enqueue { [held] in ran += held.released.count + 1 }
            _ = driven.runtime.setTimer(after: millisecond) { [held] in
                ran += held.released.count + 1
            }
            _ = driven.runtime.setTimer(after: 0) { [held] in ran += held.released.count + 1 }
            _ = driven.runtime.requestFrame { [held] _ in ran += held.released.count + 1 }
        }
        driven.advance(to: 0)
        #expect(released.count == 0)

        driven.runtime.close()
        #expect(released.count == 1)

        driven.runtime.enqueue { ran += 1 }
        #expect(driven.runtime.setTimer(after: 0) { ran += 1 } == 0)
        #expect(driven.runtime.requestFrame { _ in ran += 1 } == 0)
        driven.advance(to: 10 * millisecond)
        driven.runTasks()
        driven.runtime.deliverFrame(at: 1)
        #expect(ran == 0)
        #expect(!driven.runtime.hasQueuedTasks)

        let error = #expect(throws: JavaScriptError.self) { try driven.run("1") }
        #expect(error?.message == "The JavaScript runtime is closed")
        driven.runtime.close()
    }
}

@Suite
@MainActor
struct MainActorJavaScriptRuntimeTests {
    /// Lets the main actor run jobs until `condition` holds.
    private func wait(for condition: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while try !condition() {
            try #require(ContinuousClock.now < deadline, "The main actor never ran the work")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private func note(_ entry: String, in runtime: JavaScriptRuntime) {
        _ = try? runtime.evaluate(
            "log.push('\(entry)'); Promise.resolve().then(() => log.push('\(entry)+'))",
            sourceURL: "test.js")
    }

    @Test
    func theMainActorRunsTasksThenTheTimersThatComeDue() async throws {
        var frameRequests = 0
        let runtime = JavaScriptRuntime.main(classes: JavaScriptClasses()) { frameRequests += 1 }
        defer { runtime.close() }
        _ = try runtime.evaluate("globalThis.log = []", sourceURL: "test.js")

        _ = runtime.setTimer(after: 2 * millisecond) { [unowned runtime] in
            note("timer", in: runtime)
        }
        runtime.enqueue { [unowned runtime] in note("first", in: runtime) }
        runtime.enqueue { [unowned runtime] in note("second", in: runtime) }
        _ = runtime.requestFrame { _ in }
        #expect(frameRequests == 1)
        // Nothing runs until this job gives up the main actor.
        #expect(try runtime.evaluate("log.length", sourceURL: "test.js") == "0")

        try await wait { try runtime.evaluate("log.length", sourceURL: "test.js") == "6" }
        #expect(
            try runtime.evaluate("log.join(' ')", sourceURL: "test.js")
                == "first first+ second second+ timer timer+")
    }

    @Test
    func aRepeatingTimerRunsUntilItIsCleared() async throws {
        let runtime = JavaScriptRuntime.main(classes: JavaScriptClasses()) {}
        defer { runtime.close() }
        var runs = 0
        var timer: UInt64 = 0
        timer = runtime.setTimer(after: millisecond, repeats: true) { [unowned runtime] in
            runs += 1
            if runs == 3 { runtime.clearTimer(timer) }
        }
        try await wait { runs == 3 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(runs == 3)
    }

    @Test
    func aReplacedRuntimesWaitingWorkNeverRuns() async throws {
        var ranInReplaced = 0
        var replaced: JavaScriptRuntime? = JavaScriptRuntime.main(classes: JavaScriptClasses()) {}
        replaced?.enqueue { ranInReplaced += 1 }
        _ = replaced?.setTimer(after: 0) { ranInReplaced += 1 }
        _ = replaced?.setTimer(after: millisecond, repeats: true) { ranInReplaced += 1 }
        replaced?.close()
        replaced = nil

        let runtime = JavaScriptRuntime.main(classes: JavaScriptClasses()) {}
        defer { runtime.close() }
        var ran = 0
        runtime.enqueue { ran += 1 }
        _ = runtime.setTimer(after: 2 * millisecond) { ran += 1 }
        try await wait { ran == 2 }
        #expect(ranInReplaced == 0)
    }
}
