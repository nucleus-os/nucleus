import Glibc
internal import BitmeadowSynchronization
import Testing

@testable import CompositorRendererLinux

/// The thread a renderer lives on runs what it is given in one order, and the
/// desktop hears its answers in turns of its own. Each wait here ends with
/// what it waits for; the limits only keep a failure from hanging.
@Suite struct OwnerThreadTests {
    /// Something that lives on the thread, as a renderer does.
    private actor Resident {
        private let thread: OwnerThread
        nonisolated var unownedExecutor: UnownedSerialExecutor {
            unsafe thread.asUnownedSerialExecutor()
        }
        private let log: ReleaseLog

        init(on thread: OwnerThread, log: ReleaseLog) {
            self.thread = thread
            self.log = log
        }

        /// Returns the kernel's number of the thread it ran on.
        func note(_ name: String) -> Int32 {
            log.handler(name)()
            return gettid()
        }

        nonisolated func post(_ name: String) {
            thread.perform {
                self.assumeIsolated { resident in _ = resident.note(name) }
            }
        }

        isolated deinit { log.handler("resident")() }
    }

    /// Runs `released` once nothing holds it.
    private final class Token: Sendable {
        private let released: @Sendable () -> Void
        init(_ released: @escaping @Sendable () -> Void) { self.released = released }
        deinit { released() }
    }

    private static func wait(for done: () -> Bool) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !done(), ContinuousClock.now < deadline { usleep(1_000) }
    }

    /// Closures and an actor's jobs share the thread and their order.
    @MainActor
    @Test func callsAndJobsRunInTheOrderTheyWereGiven() async throws {
        let log = ReleaseLog()
        let thread = try #require(OwnerThread(name: "bitmeadow-test"))
        defer { thread.end() }
        let resident = Resident(on: thread, log: log)
        var expected: [String] = []
        var threads: Set<Int32> = []
        for round in 0..<100 {
            resident.post("call \(round)")
            threads.insert(await resident.note("job \(round)"))
            expected += ["call \(round)", "job \(round)"]
        }
        #expect(log.released == expected)
        #expect(threads.count == 1)
        #expect(!threads.contains(gettid()))
    }

    /// Whoever awaits a job finds nothing left of what was given before it,
    /// so an awaited end leaves nothing on the thread.
    @MainActor
    @Test func whatACallHeldIsGoneWhenTheNextJobRuns() async throws {
        let log = ReleaseLog()
        let thread = try #require(OwnerThread(name: "bitmeadow-test"))
        defer { thread.end() }
        let resident = Resident(on: thread, log: log)
        for round in 0..<100 {
            let token = Token(log.handler("token \(round)"))
            thread.perform { withExtendedLifetime(token) {} }
            _ = consume token
            _ = await resident.note("job \(round)")
        }
        #expect(log.released == (0..<100).flatMap { ["token \($0)", "job \($0)"] })
    }

    /// An idle thread takes a turn, then sleeps until new work or what the
    /// turn named.
    @Test func anIdleThreadTurnsWhenWhatItWaitsForIsReady() throws {
        let thread = try #require(OwnerThread(name: "bitmeadow-test"))
        defer { thread.end() }
        var ends: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&ends, O_CLOEXEC | O_NONBLOCK) == 0)
        let (reader, writer) = (ends[0], ends[1])
        defer {
            close(reader)
            close(writer)
        }
        let turns = Lock(0)
        let received = Lock(0)
        thread.turn = {
            turns.withLock { $0 += 1 }
            var byte: UInt8 = 0
            while unsafe read(reader, &byte, 1) == 1 { received.withLock { $0 += 1 } }
            return .init(descriptors: [reader])
        }
        // The first turn follows the first work.
        thread.perform {}
        Self.wait { turns.withLock { $0 } > 0 }
        for count in 1...10 {
            var byte: UInt8 = 1
            #expect(unsafe write(writer, &byte, 1) == 1)
            Self.wait { received.withLock { $0 } == count }
            #expect(received.withLock { $0 } == count)
        }

        // A limit ends the sleep too, with nothing else to wait for.
        turns.withLock { $0 = 0 }
        thread.turn = {
            turns.withLock { $0 += 1 }
            return .init(timeoutNs: 1_000_000)
        }
        thread.perform {}
        Self.wait { turns.withLock { $0 } >= 5 }
        #expect(turns.withLock { $0 } >= 5)
    }

    /// A thread is busy from the start of the piece it runs until it sleeps,
    /// so the desktop can tell a thread held in one piece from one that keeps
    /// working through many.
    @Test func aThreadIsBusySinceThePieceItRunsBegan() throws {
        let thread = try #require(OwnerThread(name: "bitmeadow-test"))
        defer { thread.end() }
        // A thread that has not started yet is not busy either.
        let started = Lock(false)
        thread.perform { started.withLock { $0 = true } }
        Self.wait { started.withLock { $0 } }
        Self.wait { thread.busySinceNanoseconds == nil }
        #expect(thread.busySinceNanoseconds == nil, "an idle thread is busy")

        let held = Lock(true)
        let running = Lock(false)
        var before = timespec()
        unsafe clock_gettime(CLOCK_MONOTONIC, &before)
        thread.perform {
            running.withLock { $0 = true }
            while held.withLock({ $0 }) { usleep(1_000) }
        }
        Self.wait { running.withLock { $0 } }
        let since = try #require(thread.busySinceNanoseconds, "a working thread is not busy")
        #expect(since >= UInt64(before.tv_sec) * 1_000_000_000 + UInt64(before.tv_nsec))
        usleep(20_000)
        #expect(thread.busySinceNanoseconds == since, "the piece began again while it ran")

        // A piece after it begins anew, and the thread is idle once it sleeps.
        held.withLock { $0 = false }
        let next = Lock<UInt64?>(nil)
        thread.perform { next.withLock { $0 = thread.busySinceNanoseconds } }
        Self.wait { next.withLock { $0 } != nil }
        #expect(try #require(next.withLock { $0 }) > since, "the next piece kept the first's start")
        Self.wait { thread.busySinceNanoseconds == nil }
        #expect(thread.busySinceNanoseconds == nil, "a thread that went to sleep is busy")
    }

    /// The thread runs what it was given before it goes, also the release of
    /// what lives on it, and takes nothing with it.
    @Test func anEndedThreadFinishesAndGoes() throws {
        let log = ReleaseLog()
        weak var released: OwnerThread?
        do {
            let thread = try #require(OwnerThread(name: "bitmeadow-test"))
            released = thread
            let resident = Resident(on: thread, log: log)
            for round in 0..<10 { resident.post("call \(round)") }
            let token = Token(log.handler("turn"))
            thread.turn = {
                withExtendedLifetime(token) {}
                return .init()
            }
            thread.perform { thread.end() }
        }
        Self.wait { released == nil && log.released.count == 12 }
        #expect(released == nil)
        #expect(log.released.prefix(10) == (0..<10).map { "call \($0)" }[...])
        #expect(Set(log.released.suffix(2)) == ["resident", "turn"])
    }

    /// Answers wait for a turn, wake the desktop once for each, and come in
    /// the order they were given.
    @MainActor
    @Test func answersWaitForATurnAndWakeTheDesktopOnce() async throws {
        let wakes = Lock(0)
        let answers = RenderAnswers { wakes.withLock { $0 += 1 } }
        let log = ReleaseLog()
        let thread = try #require(OwnerThread(name: "bitmeadow-test"))
        defer { thread.end() }
        let resident = Resident(on: thread, log: log)
        var heard: [Int] = []
        let hear: @MainActor (Int) -> Void = { heard.append($0) }
        thread.perform { [answers] in
            for value in 0..<3 {
                // One asked for during a turn waits for the next.
                answers.add {
                    hear(value)
                    answers.add { hear(value + 10) }
                }
            }
        }
        _ = await resident.note("asked")
        #expect(heard.isEmpty)
        #expect(wakes.withLock { $0 } == 1)
        answers.deliver()
        #expect(heard == [0, 1, 2])
        #expect(wakes.withLock { $0 } == 2)
        answers.deliver()
        #expect(heard == [0, 1, 2, 10, 11, 12])
        answers.deliver()
        #expect(heard.count == 6)
        #expect(wakes.withLock { $0 } == 2)
    }

    /// What a `ThreadOwner` keeps for a test.
    private final class Kept: ThreadResident {
        private let released: @Sendable () -> Void
        init(_ released: @escaping @Sendable () -> Void) { self.released = released }
        deinit { released() }
        func turn() -> OwnerThread.Wait { .init() }
    }

    /// Every request is answered once: by the first who answers it, or with
    /// what it was made with when it ends with the thread it went to. It can
    /// pass through two threads on its way.
    @MainActor
    @Test func everyRequestIsAnsweredOnceAlsoByAnOwnerThatEnded() async throws {
        let log = ReleaseLog()
        let answers = RenderAnswers(wake: {})
        let first = try #require(
            await ThreadOwner.start(named: "bitmeadow-test") { Kept(log.handler("first")) })
        let second = try #require(
            await ThreadOwner.start(named: "bitmeadow-test") { Kept(log.handler("second")) })
        var heard: [Int] = []
        func ask(_ request: Int) {
            let answer = OwedAnswer(answers, unanswered: -request) { heard.append($0) }
            first.post { _ in
                second.post { _ in
                    answer.give(request)
                    answer.give(0)
                }
            }
        }
        for request in 1...100 { ask(request) }
        // An owner that ends did everything asked of it before.
        await first.end()
        for request in 101...200 { ask(request) }
        await second.end()
        #expect(log.released == ["first", "second"])
        await first.end()
        answers.deliver()
        #expect(heard.sorted() == (101...200).map { -$0 }.reversed() + Array(1...100))
        #expect(await first.run { _ in true } == nil)
    }

    /// The last answers are heard when no turn is left, wherever their last
    /// holder lets go.
    @MainActor
    @Test func answersThatNoTurnHeardAreHeardWithTheLastHolder() async throws {
        let thread = try #require(OwnerThread(name: "bitmeadow-test"))
        defer { thread.end() }
        await withCheckedContinuation { heard in
            let answers = RenderAnswers(wake: {})
            thread.perform { answers.add { heard.resume() } }
        }
    }
}
