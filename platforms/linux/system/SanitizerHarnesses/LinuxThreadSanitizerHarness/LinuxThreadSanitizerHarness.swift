import Dispatch
import Glibc
import LinuxReactor
import LinuxReactorC

@main
enum BitmeadowLinuxThreadSanitizerHarness {
    @MainActor
    static func main() {
        LinuxMainRunLoop.run { await stressReactor() }
    }

    @MainActor
    private static func stressReactor() async -> Int32 {
        do {
            let reactor = try LinuxHostReactor(queueDepth: 16)

            for round in 0..<256 {
                if round.isMultiple(of: 2) {
                    // Race the wake against the wait going to sleep.
                    DispatchQueue.global().async { reactor.wake() }
                } else {
                    // The task shares the waiter's thread, so this wake always
                    // finds it asleep and reaches it through the run loop.
                    Task { @MainActor in
                        DispatchQueue.global().async { reactor.wake() }
                    }
                }
                let batch = try await reactor.wait(
                    interests: [],
                    timeoutNanoseconds: 1_000_000_000)
                guard batch.wasExplicitlyWoken else { return 4 }
            }

            let waitMetrics = reactor.metrics
            guard waitMetrics.waitCalls == 256,
                waitMetrics.batchesReturned == 256,
                waitMetrics.completionSourceWakeups >= 128,
                waitMetrics.controlSignalWriteFailures == 0
            else { return 5 }

            let group = DispatchGroup()
            for _ in 0..<8 {
                group.enter()
                DispatchQueue.global().async {
                    for _ in 0..<4_096 {
                        reactor.wake()
                    }
                    group.leave()
                }
            }

            reactor.shutdown()
            group.wait()

            var replacements: [Int32] = []
            for _ in 0..<8 {
                let descriptor = bitmeadow_linux_reactor_create_event_fd()
                guard descriptor >= 0 else { return 2 }
                replacements.append(descriptor)
            }
            defer {
                for descriptor in replacements {
                    _ = Glibc.close(descriptor)
                }
            }

            DispatchQueue.concurrentPerform(iterations: 4_096) { _ in
                reactor.wake()
            }
            guard
                replacements.allSatisfy({
                    bitmeadow_linux_reactor_drain_counter($0) == 0
                })
            else { return 3 }
            return 0
        } catch {
            return 1
        }
    }
}
