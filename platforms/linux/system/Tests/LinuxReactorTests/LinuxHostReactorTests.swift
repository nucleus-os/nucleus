import Foundation
import Glibc
import LinuxReactor
import LinuxReactorC
import Testing

@Suite(.serialized)
@MainActor
struct LinuxHostReactorTests {
    @Test
    func waitingSuspendsTheMainActor() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        var taskRan = false

        Task { @MainActor in
            taskRan = true
            reactor.wake()
        }

        let batch = try await reactor.wait(
            interests: [],
            timeoutNanoseconds: 1_000_000_000)
        #expect(taskRan)
        #expect(batch.wasExplicitlyWoken)
        #expect(!batch.didReachDeadline)
        let metrics = reactor.metrics
        // A resume latency is reported only where there was a suspension to
        // measure. A wake is available the instant it is issued, so it can
        // resume the continuation immediately, or already be a completion by
        // the time the first drain runs, and the reactor documents that it
        // then has nothing to report. Which of those happens is the
        // scheduler's to decide and not something this test can arrange, so
        // what it holds the reactor to is that the two agree.
        // `deadlineResumeReportsExecutorLatency` covers the measurement
        // itself, against a wakeup that cannot arrive early.
        if batch.executorResumeLatencyNanoseconds != nil {
            #expect(metrics.immediateContinuationResumes == 0)
        } else {
            #expect(metrics.maximumExecutorResumeLatencyNanoseconds == 0)
        }
        #expect(metrics.waitCalls == 1)
        #expect(metrics.batchesReturned == 1)
        #expect(metrics.pollsPrepared == 2)
        #expect(metrics.submissionCalls == 1)
        #expect(metrics.requestsSubmitted == 2)
        #expect(metrics.completionsConsumed >= 1)
        #expect(metrics.completionSourceWakeups >= 1)
        #expect(metrics.controlSignalWriteFailures == 0)
        await reactor.shutdown()
    }

    /// The measurement `waitingSuspendsTheMainActor` cannot pin down.
    ///
    /// A deadline is the one wakeup that cannot be ready early: nothing can
    /// complete an idle wait before it elapses, so the continuation has to
    /// suspend to observe it and the resume carries a latency by
    /// construction.
    @Test
    func deadlineResumeReportsExecutorLatency() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        let batch = try await reactor.wait(
            interests: [],
            // Far longer than the window this has to clear -- submitting the
            // timeout and reaching the first drain -- which is the window
            // that makes a wake-driven measurement racy under load.
            timeoutNanoseconds: 200_000_000)

        #expect(batch.didReachDeadline)
        let latency = try #require(batch.executorResumeLatencyNanoseconds)
        let metrics = reactor.metrics
        #expect(metrics.immediateContinuationResumes == 0)
        #expect(metrics.maximumExecutorResumeLatencyNanoseconds == latency)
        await reactor.shutdown()
    }

    @Test
    func explicitWakeBurstsCoalesceBeforeEnteringTheKernel() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)

        for _ in 0..<32 {
            reactor.wake()
        }
        let batch = try await reactor.wait(
            interests: [],
            timeoutNanoseconds: 1_000_000_000)

        #expect(batch.wasExplicitlyWoken)
        let metrics = reactor.metrics
        #expect(metrics.explicitWakeRequests == 32)
        #expect(metrics.controlSignalWrites == 1)
        #expect(metrics.coalescedControlWakeRequests == 31)
        #expect(metrics.controlSignalWriteFailures == 0)
        await reactor.shutdown()
    }

    @Test
    func readinessCarriesThePollMaskAndRearms() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        var descriptors = [Int32](repeating: -1, count: 2)
        let pipeCreated =
            unsafe nucleus_linux_reactor_create_pipe(&descriptors) == 0
        #expect(pipeCreated)
        let descriptor = descriptors[0]
        defer {
            _ = Glibc.close(descriptors[0])
            _ = Glibc.close(descriptors[1])
        }
        let interest = LinuxReactorInterest(
            token: 42,
            fileDescriptor: descriptor,
            events: Int16(POLLIN))

        signal(descriptors[1])
        var batch = try await reactor.wait(
            interests: [interest],
            timeoutNanoseconds: 1_000_000_000)
        #expect(
            batch.events == [
                LinuxReactorEvent(
                    token: 42,
                    result: Int32(POLLIN))
            ])
        drain(descriptor)

        signal(descriptors[1])
        batch = try await reactor.wait(
            interests: [interest],
            timeoutNanoseconds: 1_000_000_000)
        #expect(batch.events.first?.token == 42)
        #expect(
            batch.events.first.map {
                $0.returnedEvents & Int16(POLLIN) != 0
            } == true)
        await reactor.shutdown()
    }

    @Test
    func finiteDeadlineDoesNotNeedAnotherDescriptor() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        let batch = try await reactor.wait(
            interests: [],
            timeoutNanoseconds: 1_000_000)
        #expect(batch.didReachDeadline)
        #expect(batch.events.isEmpty)
        await reactor.shutdown()
    }

    @Test
    func invalidRequestedPollBitsAreRejected() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        var descriptors = [Int32](repeating: -1, count: 2)
        let pipeCreated =
            unsafe nucleus_linux_reactor_create_pipe(&descriptors) == 0
        #expect(pipeCreated)
        defer {
            for descriptor in descriptors { _ = Glibc.close(descriptor) }
        }

        do {
            _ = try await reactor.wait(
                interests: [
                    .init(
                        token: 52,
                        fileDescriptor: descriptors[0],
                        events: Int16(POLLERR))
                ],
                timeoutNanoseconds: nil)
            Issue.record("reactor accepted a result-only poll bit")
        } catch let error {
            #expect(
                error
                    == .invalidInterest(
                        token: 52,
                        fileDescriptor: descriptors[0],
                        events: Int16(POLLERR)))
        }
        await reactor.shutdown()
    }

    @Test
    func multishotPollSurvivesSeparateReadinessTransitions() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        var descriptors = [Int32](repeating: -1, count: 2)
        let pipeCreated =
            unsafe nucleus_linux_reactor_create_pipe(&descriptors) == 0
        #expect(pipeCreated)
        defer {
            for descriptor in descriptors { _ = Glibc.close(descriptor) }
        }
        let interest = LinuxReactorInterest(
            token: 51,
            fileDescriptor: descriptors[0],
            events: Int16(POLLIN),
            mode: .multishot)

        for _ in 0..<2 {
            signal(descriptors[1])
            let batch = try await reactor.wait(
                interests: [interest],
                timeoutNanoseconds: 1_000_000_000)
            #expect(
                batch.events.contains { event in
                    event.token == 51
                        && event.returnedEvents & Int16(POLLIN) != 0
                })
            drain(descriptors[0])
        }
        await reactor.shutdown()
    }

    @Test
    func completionBudgetReturnsControlBetweenReadinessBursts() async throws {
        let reactor = try LinuxHostReactor(
            queueDepth: 16,
            completionBudget: 1)
        var pipes = [[Int32]]()
        for _ in 0..<3 {
            var descriptors = [Int32](repeating: -1, count: 2)
            let pipeCreated =
                unsafe nucleus_linux_reactor_create_pipe(&descriptors) == 0
            #expect(pipeCreated)
            pipes.append(descriptors)
        }
        defer {
            for descriptor in pipes.flatMap({ $0 }) {
                _ = Glibc.close(descriptor)
            }
        }
        var interests = pipes.enumerated().map { index, descriptors in
            LinuxReactorInterest(
                token: UInt64(100 + index),
                fileDescriptor: descriptors[0],
                events: Int16(POLLIN))
        }

        reactor.wake()
        _ = try await reactor.wait(
            interests: interests,
            timeoutNanoseconds: nil)
        for descriptors in pipes { signal(descriptors[1]) }

        var delivered = Set<UInt64>()
        var observedBoundedBacklog = false
        while delivered.count < pipes.count {
            let batch = try await reactor.wait(
                interests: interests,
                timeoutNanoseconds: 1_000_000_000)
            #expect(batch.events.count <= 1)
            observedBoundedBacklog =
                observedBoundedBacklog
                || batch.didExhaustCompletionBudget
            for event in batch.events where delivered.insert(event.token).inserted {
                drain(pipes[Int(event.token - 100)][0])
            }
            interests.removeAll { delivered.contains($0.token) }
        }
        #expect(delivered == Set([100, 101, 102]))
        #expect(observedBoundedBacklog)
        #expect(reactor.metrics.completionBudgetExhaustions >= 1)
        #expect(reactor.metrics.pollsPrepared == 5)
        await reactor.shutdown()
    }

    @Test
    func replacingATokenRejectsTheCancelledDescriptorsCompletion() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        var firstPipe = [Int32](repeating: -1, count: 2)
        var secondPipe = [Int32](repeating: -1, count: 2)
        let firstPipeCreated =
            unsafe nucleus_linux_reactor_create_pipe(&firstPipe) == 0
        let secondPipeCreated =
            unsafe nucleus_linux_reactor_create_pipe(&secondPipe) == 0
        #expect(firstPipeCreated)
        #expect(secondPipeCreated)
        let first = firstPipe[0]
        let second = secondPipe[0]
        defer {
            for descriptor in firstPipe + secondPipe {
                _ = Glibc.close(descriptor)
            }
        }

        reactor.wake()
        _ = try await reactor.wait(
            interests: [
                .init(
                    token: 7,
                    fileDescriptor: first,
                    events: Int16(POLLIN))
            ],
            timeoutNanoseconds: nil)

        signal(secondPipe[1])
        let batch = try await reactor.wait(
            interests: [
                .init(
                    token: 7,
                    fileDescriptor: second,
                    events: Int16(POLLIN))
            ],
            timeoutNanoseconds: 1_000_000_000)
        #expect(batch.events.count == 1)
        #expect(batch.events[0].token == 7)
        #expect(batch.events[0].failureCode == nil)
        #expect(reactor.metrics.cancellationsPrepared == 1)
        await reactor.shutdown()
    }

    @Test
    func removingAnInterestCancelsItsOutstandingPoll() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        var descriptors = [Int32](repeating: -1, count: 2)
        let pipeCreated =
            unsafe nucleus_linux_reactor_create_pipe(&descriptors) == 0
        #expect(pipeCreated)
        defer {
            for descriptor in descriptors { _ = Glibc.close(descriptor) }
        }

        reactor.wake()
        _ = try await reactor.wait(
            interests: [
                .init(
                    token: 19,
                    fileDescriptor: descriptors[0],
                    events: Int16(POLLIN))
            ],
            timeoutNanoseconds: nil)

        signal(descriptors[1])
        let batch = try await reactor.wait(
            interests: [],
            timeoutNanoseconds: 1_000_000)
        #expect(batch.didReachDeadline)
        #expect(batch.events.isEmpty)
        await reactor.shutdown()
    }

    @Test
    func shutdownResumesAnOutstandingWait() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        let waiter = Task { @MainActor in
            try await reactor.wait(
                interests: [],
                timeoutNanoseconds: nil)
        }
        await Task.yield()
        await reactor.shutdown()

        do {
            _ = try await waiter.value
            Issue.record("stopped reactor unexpectedly produced a batch")
        } catch let error as LinuxHostReactorError {
            #expect(error == .stopped)
        } catch {
            Issue.record("unexpected reactor error: \(error)")
        }
    }

    @Test
    func cancellationResumesAnOutstandingWaitExactlyOnce() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        let waiter = Task { @MainActor in
            try await reactor.wait(
                interests: [],
                timeoutNanoseconds: nil)
        }
        await Task.yield()

        waiter.cancel()
        do {
            _ = try await waiter.value
            Issue.record("cancelled reactor wait unexpectedly produced a batch")
        } catch let error as LinuxHostReactorError {
            #expect(error == .cancelled)
        } catch {
            Issue.record("unexpected reactor error: \(error)")
        }

        reactor.wake()
        await reactor.shutdown()
    }

    @Test
    func wakeAfterShutdownCannotSignalAReusedDescriptor() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        await reactor.shutdown()

        var replacements: [Int32] = []
        for _ in 0..<4 {
            let descriptor = nucleus_linux_reactor_create_event_fd()
            #expect(descriptor >= 0)
            replacements.append(descriptor)
        }
        defer {
            for descriptor in replacements { _ = Glibc.close(descriptor) }
        }

        reactor.wake()
        for descriptor in replacements {
            #expect(nucleus_linux_reactor_drain_counter(descriptor) == 0)
        }
    }

    @Test
    func repeatedShutdownReturnsKernelResourcesToBaseline() async throws {
        let warmup = try LinuxHostReactor(queueDepth: 16)
        warmup.wake()
        _ = try await warmup.wait(
            interests: [],
            timeoutNanoseconds: 1_000_000_000)
        await warmup.shutdown()

        let baselineDescriptors = try processEntryCount(at: "/proc/self/fd")
        let baselineWorkers = try ioUringWorkerCount()

        for _ in 0..<32 {
            let reactor = try LinuxHostReactor(queueDepth: 16)
            reactor.wake()
            _ = try await reactor.wait(
                interests: [],
                timeoutNanoseconds: 1_000_000_000)
            await reactor.shutdown()
            #expect(
                try processEntryCount(at: "/proc/self/fd")
                    == baselineDescriptors)
        }

        // A ring's io_uring workers exit after the ring closes, not with it;
        // a reactor that leaked its ring would keep them.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while try ioUringWorkerCount() > baselineWorkers, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try ioUringWorkerCount() <= baselineWorkers)
    }

    private func signal(_ descriptor: Int32) {
        var value: UInt8 = 1
        let count = withUnsafeBytes(of: &value) {
            unsafe Glibc.write(
                descriptor, $0.baseAddress, $0.count)
        }
        #expect(count == MemoryLayout<UInt8>.size)
    }

    private func drain(_ descriptor: Int32) {
        var value: UInt8 = 0
        let count = withUnsafeMutableBytes(of: &value) {
            unsafe Glibc.read(
                descriptor, $0.baseAddress, $0.count)
        }
        #expect(count == MemoryLayout<UInt8>.size)
    }

    private func processEntryCount(at path: String) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: path).count
    }

    /// The process's io_uring worker threads, which the kernel names
    /// `iou-*`. Every other thread belongs to pools the process shares, such
    /// as Dispatch's and Swift concurrency's, which grow with whatever else
    /// runs.
    private func ioUringWorkerCount() throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: "/proc/self/task").count { task in
            let comm = try? String(contentsOfFile: "/proc/self/task/\(task)/comm", encoding: .utf8)
            return comm?.hasPrefix("iou-") == true
        }
    }
}
