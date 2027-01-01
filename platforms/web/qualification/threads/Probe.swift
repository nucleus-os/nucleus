import Observation
import Synchronization

@Observable
private final class Model {
    var value = 0
    var unrelated = 0
}

private func checkMacro() {
    let count = Counter()
    weak var released: Model?
    do {
        let model = Model()
        released = model
        for update in 1...2 {
            _ = withObservationTracking {
                model.value
            } onChange: {
                count.increment()
            }
            model.unrelated += 1
            precondition(count.value == update - 1)
            model.value += 1
            precondition(count.value == update)
        }
    }
    precondition(released == nil)
}

private final class Counter: Sendable {
    private let storage = Atomic<Int>(0)
    var value: Int { storage.load(ordering: .relaxed) }
    func increment() { storage.wrappingAdd(1, ordering: .relaxed) }
}

// Both pthreads use one registrar, each with its own key. No mutable UI
// model is shared. Cancelling willSet must prevent didSet, and installing
// a new observation inside the callback must not deadlock.
@c(checkRegistrar)
func checkRegistrar(_ pointer: UnsafeMutableRawPointer, _ first: Bool) {
    let payload = Unmanaged<Payload>.fromOpaque(pointer).takeUnretainedValue()
    let count = Counter()
    for i in 0..<1000 {
        withObservationTracking(options: [.willSet, .didSet]) {
            payload.read(first)
        } onChange: { event in
            precondition(event.kind == .willSet)
            event.cancel()
            count.increment()
            withObservationTracking {
                payload.read(first)
            } onChange: {
                count.increment()
            }
        }
        payload.change(first)
        payload.change(first)
        precondition(count.value == 2 * (i + 1))
    }
}

// The coordinator owns the initial +1 until both workers have joined.
// Each visitor independently balances a second +1 across a C boundary.
private final class Payload: Observable, Sendable {
    let registrar = ObservationRegistrar()
    let left = 1
    let right = 2

    func read(_ first: Bool) {
        registrar.access(self, keyPath: first ? \.left : \.right)
    }

    func change(_ first: Bool) {
        registrar.withMutation(of: self, keyPath: first ? \.left : \.right) {}
    }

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
    checkMacro()
    return Unmanaged.passRetained(Payload(finalized)).toOpaque()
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
