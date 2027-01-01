import Dispatch
internal import BitmeadowSynchronization
import Testing

@testable import CompositorRendererLinux

/// The threads that prepare frames take the most urgent first, keep one for a
/// frame that comes late and leave none waiting behind frames that came after
/// it was due.
@Suite struct PreparationPoolTests {
    private struct Display {
        let id: UInt64
        let hz: UInt64
        let costNs: UInt64
        var periodNs: UInt64 { 1_000_000_000 / hz }
    }

    private struct Served {
        let display: UInt64
        let askedNs: UInt64
        let startedNs: UInt64
        let endedNs: UInt64
        let targetNs: UInt64
    }

    /// Serve every display's frames for one second of virtual time. Each asks
    /// for a frame at every refresh, to be seen at the next, and asks for no
    /// other until it has it.
    private func serve(_ displays: [Display], workers: Int) -> [Served] {
        var queue = PreparationQueue<(askedNs: UInt64, targetNs: UInt64)>()
        var next = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, UInt64(0)) })
        var running: [(endNs: UInt64, frame: Served)] = []
        var served: [Served] = []
        var now: UInt64 = 0
        while now < 1_000_000_000 {
            for frame in running where frame.endNs <= now {
                queue.finished(frame.frame.display, took: frame.endNs - frame.frame.startedNs)
                served.append(frame.frame)
                let display = displays.first { $0.id == frame.frame.display }!
                next[display.id] = (now / display.periodNs + 1) * display.periodNs
            }
            running.removeAll { $0.endNs <= now }
            for display in displays where next[display.id]! <= now {
                next[display.id] = .max
                let target = now + display.periodNs
                queue.add(
                    outputID: display.id, targetNs: target, nowNs: now, work: (now, target))
            }
            while let frame = queue.next(
                nowNs: now, free: workers - running.count, of: workers)
            {
                let cost = displays.first { $0.id == frame.outputID }!.costNs
                running.append(
                    (
                        now + cost,
                        Served(
                            display: frame.outputID, askedNs: frame.work.askedNs, startedNs: now,
                            endedNs: now + cost, targetNs: frame.work.targetNs)
                    ))
            }
            now = min(running.map(\.endNs).min() ?? .max, next.values.min()!)
        }
        return served
    }

    private static let mixed = [
        Display(id: 1, hz: 60, costNs: 6_000_000), Display(id: 2, hz: 144, costNs: 1_500_000),
        Display(id: 3, hz: 240, costNs: 700_000),
    ]

    /// A 60 Hz display whose frames take 6 ms to prepare costs the 144 and
    /// 240 Hz displays beside it no refresh.
    @Test func aSlowDisplayHoldsUpNoFasterOne() {
        let served = serve(Self.mixed, workers: 2)
        #expect(served.allSatisfy { $0.endedNs <= $0.targetNs })
        for display in Self.mixed {
            let count = served.filter { $0.display == display.id }.count
            #expect(count >= Int(display.hz) - 2, "display \(display.id) got \(count) frames")
        }
    }

    /// One thread cannot meet every target, and still serves every display: a
    /// frame waits for no more than one frame of each other display and the
    /// one under way.
    @Test func oneThreadServesEveryDisplay() {
        let served = serve(Self.mixed, workers: 1)
        let bound = Self.mixed.reduce(0) { $0 + $1.costNs } + 6_000_000
        #expect(served.allSatisfy { $0.startedNs - $0.askedNs <= bound })
        for display in Self.mixed {
            #expect(served.filter { $0.display == display.id }.count >= 50)
        }
    }

    @Test func framesDueTogetherGoInTheOrderTheyCame() {
        var queue = PreparationQueue<Int>()
        for (index, output) in [7, 3, 5].enumerated() {
            queue.add(outputID: UInt64(output), targetNs: 10, nowNs: 0, work: index)
        }
        #expect((0..<3).map { _ in queue.next(nowNs: 0, free: 1, of: 1)?.work } == [0, 1, 2])
    }

    /// The last free thread waits for urgent work, and takes the rest once
    /// another is free.
    @Test func theLastFreeThreadIsKeptForUrgentWork() {
        var queue = PreparationQueue<String>()
        queue.add(outputID: 1, targetNs: 50_000_000, nowNs: 0, work: "later")
        #expect(queue.next(nowNs: 0, free: 1, of: 2) == nil)
        queue.add(outputID: 2, targetNs: 2_000_000, nowNs: 0, work: "urgent")
        #expect(queue.next(nowNs: 0, free: 1, of: 2)?.work == "urgent")
        #expect(queue.next(nowNs: 0, free: 2, of: 2)?.work == "later")
    }

    /// A display that asks often and is always late never passes one that was
    /// due before it asked.
    @Test func aFrameThatIsDueIsNotPassed() {
        var queue = PreparationQueue<String>()
        queue.add(outputID: 1, targetNs: 5, nowNs: 0, work: "due")
        queue.add(outputID: 2, targetNs: 1, nowNs: 10, work: "late")
        #expect(queue.next(nowNs: 10, free: 1, of: 1)?.work == "due")
    }

    /// Two displays' frames are prepared at the same time.
    @Test func twoFramesArePreparedAtOnce() {
        let pool = PreparationPool(limit: 2)
        let arrived = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
        let done = DispatchSemaphore(value: 0)
        let met = Lock(0)
        for index in 0..<2 {
            pool.prepare(outputID: UInt64(index), targetNs: 0) {
                arrived[index].signal()
                if arrived[1 - index].wait(timeout: .now() + 10) == .success {
                    met.withLock { $0 += 1 }
                }
                done.signal()
            }
        }
        for _ in 0..<2 { #expect(done.wait(timeout: .now() + 20) == .success) }
        #expect(met.withLock { $0 } == 2)
    }

    /// Every frame given to a pool is prepared, though it goes meanwhile.
    @Test func aPoolThatGoesFinishesItsFrames() {
        let done = DispatchSemaphore(value: 0)
        do {
            let pool = PreparationPool(limit: 1)
            for output in 0..<8 {
                pool.prepare(outputID: UInt64(output), targetNs: 0) { done.signal() }
            }
        }
        for _ in 0..<8 { #expect(done.wait(timeout: .now() + 10) == .success) }
    }
}
