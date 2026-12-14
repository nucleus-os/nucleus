import CRT

private actor Counter {
    var value = 0
    func increment() { value += 1 }
}

@main
struct GamesScheduling {
    static func main() async throws {
        print("Scheduling started")
        fflush(nil)
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<32 {
                group.addTask { await counter.increment() }
            }
        }
        let total = await counter.value
        precondition(total == 32)
        print("Actor work completed")
        fflush(nil)

        let clock = ContinuousClock()
        let start = clock.now
        try await Task.sleep(for: .milliseconds(30))
        precondition(start.duration(to: clock.now) >= .milliseconds(30))
        print("Delayed wakeup completed")
        fflush(nil)

        let sleeper = Task.detached { try await Task.sleep(for: .seconds(120)) }
        try await Task.sleep(for: .milliseconds(20))
        sleeper.cancel()
        do {
            try await sleeper.value
            preconditionFailure("Cancelled task returned successfully")
        } catch is CancellationError {
            print("Cancellation completed")
            fflush(nil)
        }
    }
}
