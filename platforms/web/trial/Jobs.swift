import NucleusSynchronization

// A browser turn services one queued job. No reentrancy under the lock.
private final class Jobs: TaskExecutor {
    let pending = Lock<[UnownedJob]>([])
    let suspended = Lock<CheckedContinuation<Int32, Never>?>(nil)
    let result = Lock<Int32>(0)

    func enqueue(_ job: consuming ExecutorJob) {
        let item = UnownedJob(job)
        pending.withLock { $0.append(item) }
    }

    func service() {
        let next = pending.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        next?.runSynchronously(on: asUnownedTaskExecutor())
    }
}

private let jobs = Jobs()

@c(serviceJob)
public func serviceJob(_ step: Int32) -> Int32 {
    switch step {
    case 0:
        precondition(CommandLine.arguments.count == 1)
        var rng = SystemRandomNumberGenerator()
        let value = rng.next()
        Task(executorPreference: jobs) {
            let bytes = [UInt8](repeating: UInt8(truncatingIfNeeded: value), count: 1024)
            let input = await withCheckedContinuation { continuation in
                jobs.suspended.withLock { $0 = continuation }
            }
            precondition(bytes[Int(input)] == UInt8(truncatingIfNeeded: value))
            jobs.result.withLock { $0 = input + 1 }
        }
    case 1:
        jobs.service()
        precondition(jobs.suspended.withLock { $0 != nil })
    case 2:
        let continuation = jobs.suspended.withLock { value in
            defer { value = nil }
            return value
        }
        continuation!.resume(returning: 41)
    default:
        jobs.service()
    }
    return jobs.result.withLock { $0 }
}
