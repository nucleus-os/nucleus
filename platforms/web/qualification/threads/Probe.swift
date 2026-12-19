import Synchronization

// The coordinator owns the initial +1 until both workers have joined.
// Each visitor independently balances a second +1 across a C boundary.
private final class Payload: Sendable {
    let visits = Atomic<Int32>(0)
    let values = Array(0...42)
    let finalized: @Sendable @convention(c) () -> Void

    init(_ finalized: @escaping @Sendable @convention(c) () -> Void) {
        self.finalized = finalized
    }

    deinit { finalized() }
}

@c(makeObject)
func makeObject(_ finalized: @escaping @Sendable @convention(c) () -> Void)
    -> UnsafeMutableRawPointer
{
    Unmanaged.passRetained(Payload(finalized)).toOpaque()
}

@c(retainObject)
func retainObject(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer {
    Unmanaged<Payload>.fromOpaque(pointer).retain().toOpaque()
}

@c(readObject)
func readObject(_ pointer: UnsafeMutableRawPointer) -> Int32 {
    let value = Unmanaged<Payload>.fromOpaque(pointer).takeUnretainedValue()
    value.visits.wrappingAdd(1, ordering: .relaxed)
    return Int32(value.values.last!)
}

@c(countVisits)
func countVisits(_ pointer: UnsafeMutableRawPointer) -> Int32 {
    let value = Unmanaged<Payload>.fromOpaque(pointer).takeUnretainedValue()
    return value.visits.load(ordering: .relaxed)
}

@c(releaseObject)
func releaseObject(_ pointer: UnsafeMutableRawPointer) {
    Unmanaged<Payload>.fromOpaque(pointer).release()
}

// The queue has one slot and one consumer. A task with no suspension
// points must arrive once and observe cancellation on the worker.
private final class Worker: TaskExecutor {
    let submit: @Sendable @convention(c) (UnsafeMutableRawPointer) -> Void

    init(_ submit: @escaping @Sendable @convention(c) (UnsafeMutableRawPointer) -> Void) {
        self.submit = submit
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let entry = Entry(UnownedJob(job), self)
        submit(Unmanaged.passRetained(entry).toOpaque())
    }
}

private final class Entry {
    let job: UnownedJob
    let worker: Worker

    init(_ job: UnownedJob, _ worker: Worker) {
        self.job = job
        self.worker = worker
    }
}

@c(scheduleTask)
func scheduleTask(
    _ submit: @escaping @Sendable @convention(c) (UnsafeMutableRawPointer) -> Void,
    _ completed: @escaping @Sendable @convention(c) (Int32) -> Void
) {
    let task = Task.detached(executorPreference: Worker(submit)) {
        completed(Task.isCancelled ? 1 : 0)
    }
    task.cancel()
}

@c(runTask)
func runTask(_ pointer: UnsafeMutableRawPointer) {
    let entry = Unmanaged<Entry>.fromOpaque(pointer).takeRetainedValue()
    entry.job.runSynchronously(on: entry.worker.asUnownedTaskExecutor())
}
