import CompositorDrmC
import Glibc
internal import BitmeadowSynchronization
import Tracy

/// The frames waiting to be prepared, and which goes next: the one that has
/// to start soonest to meet its target time after what its output's frames
/// took so far. Two that start together go in the order they came.
///
/// A frame never counts as due before it came, so a frame waits at most for
/// those that were due when it was, whatever arrives later.
struct PreparationQueue<Work: Sendable>: Sendable {
    struct Frame: Sendable {
        let outputID: UInt64
        let startByNs: UInt64
        let cameNs: UInt64
        let order: UInt64
        let work: Work
    }

    /// The last free worker takes only a frame that has to start within this
    /// time, which leaves it for one that comes with less.
    static var urgentNs: UInt64 { 4_000_000 }

    private(set) var frames: [Frame] = []
    private var arrivals: UInt64 = 0
    /// What preparing each output's frames takes, following a rise at once
    /// and a fall slowly.
    private(set) var costs: [UInt64: UInt64] = [:]

    mutating func add(outputID: UInt64, targetNs: UInt64, nowNs: UInt64, work: Work) {
        let cost = costs[outputID] ?? 0
        frames.append(
            Frame(
                outputID: outputID, startByNs: max(nowNs, targetNs > cost ? targetNs - cost : 0),
                cameNs: nowNs, order: arrivals, work: work))
        arrivals += 1
    }

    /// Take the next frame for one of the `free` workers among `workers`. Nil
    /// where none waits, or where the last free worker is kept; one that
    /// finishes takes the frame then.
    mutating func next(nowNs: UInt64, free: Int, of workers: Int) -> Frame? {
        guard free > 0,
            let index = frames.indices.min(by: {
                (frames[$0].startByNs, frames[$0].order) < (frames[$1].startByNs, frames[$1].order)
            }),
            free > 1 || workers == 1 || frames[index].startByNs <= nowNs + Self.urgentNs
        else { return nil }
        return frames.remove(at: index)
    }

    /// Preparing a frame of `outputID` took `ns`.
    mutating func finished(_ outputID: UInt64, took ns: UInt64) {
        let known = costs[outputID] ?? ns
        costs[outputID] = ns >= known ? ns : known - (known - ns) / 8
    }
}

/// The threads that prepare frames, shared by every display and renderer. They
/// hold nothing of either: a frame comes with all its preparation reads.
/// Their number is bounded, and each starts when there is first work for it.
final class PreparationPool: Sendable {
    typealias Work = @Sendable () -> Void

    private struct State {
        var queue = PreparationQueue<Work>()
        var threads: [OwnerThread] = []
        /// The threads that prepare nothing now, by index.
        var free: [Int] = []
    }

    private let limit: Int
    private let state = Lock(State())

    /// A pool of at most `limit` threads, by default as many as there are
    /// processors and never more than four.
    init(limit: Int = max(1, min(4, sysconf(Int32(_SC_NPROCESSORS_ONLN))))) {
        self.limit = limit
    }

    deinit { for thread in state.withLock({ $0.threads }) { thread.end() } }

    /// Run `work`, which prepares a frame of `outputID` that should be seen at
    /// `targetNs` on `CLOCK_MONOTONIC`. Without a thread to give it to, it runs
    /// here.
    func prepare(outputID: UInt64, targetNs: UInt64, _ work: @escaping Work) {
        let hasThreads = state.withLock { state in
            if state.free.isEmpty, state.threads.count < limit,
                let thread = OwnerThread(name: "prepare-\(state.threads.count)")
            {
                state.free.append(state.threads.count)
                state.threads.append(thread)
            }
            guard !state.threads.isEmpty else { return false }
            state.queue.add(
                outputID: outputID, targetNs: targetNs, nowNs: rendererMonotonicNowNs(),
                work: work)
            return true
        }
        if hasThreads { dispatch() } else { work() }
    }

    /// Give free threads the frames that are due.
    private func dispatch() {
        state.withLock { state in
            while let index = state.free.last,
                let frame = state.queue.next(
                    nowNs: rendererMonotonicNowNs(),
                    free: state.free.count + limit - state.threads.count, of: limit)
            {
                state.free.removeLast()
                state.threads[index].perform { self.run(frame, on: index) }
            }
        }
    }

    private func run(_ frame: PreparationQueue<Work>.Frame, on index: Int) {
        let started = rendererMonotonicNowNs()
        let zone = Trace.beginZone("renderer.prepare_frame")
        if Trace.enabled {
            Trace.plot("swift.renderer.prepare.output_id", frame.outputID)
            // Waiting for a thread is the CPU's delay. What a frame waits for
            // on the GPU shows in its fence.
            Trace.plot("swift.renderer.prepare.waited_ns", started - frame.cameNs)
        }
        frame.work()
        zone.end()
        let took = rendererMonotonicNowNs() - started
        state.withLock {
            $0.queue.finished(frame.outputID, took: took)
            $0.free.append(index)
        }
        dispatch()
    }
}
