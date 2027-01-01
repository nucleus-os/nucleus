import Dispatch
import Glibc
internal import BitmeadowRendering
import RenderModel
package import Renderer
internal import BitmeadowSynchronization

private final class WakeCounter: AsyncRenderWakeSink, Sendable {
    private let count = Lock(0)

    nonisolated func signalRenderWork() {
        count.withLock { $0 += 1 }
    }

    var value: Int { count.withLock { $0 } }
}

private struct SendableQueue: @unchecked Sendable {
    let value: ImageDecodeQueue
}

@main
enum BitmeadowCoreThreadSanitizerHarness {
    static func main() {
        let mutexControl = Lock(0)
        DispatchQueue.concurrentPerform(iterations: 1_024) { _ in
            mutexControl.withLock { $0 += 1 }
        }
        guard mutexControl.withLock({ $0 }) == 1_024 else {
            exit(1)
        }
        guard exerciseRegistries() else {
            exit(4)
        }

        let wakeCounter = WakeCounter()
        let queue = ImageDecodeQueue(
            wakeSink: wakeCounter,
            workerCount: 2)
        let sendableQueue = SendableQueue(value: queue)
        let requestCount = 256
        let cancelledDivisor = 4
        let pixels = [UInt8](
            repeating: 0x80,
            count: 32 * 32 * 4)

        DispatchQueue.concurrentPerform(iterations: requestCount) { index in
            let handle = UInt64(index + 1)
            let source = ImageSource(
                content: .raw(
                    RawPixelBuffer(
                        width: 32,
                        height: 32,
                        order: .rgba,
                        pixels: pixels)))
            guard
                sendableQueue.value.submit(
                    handle: handle,
                    generation: 1,
                    source: source)
            else {
                return
            }
            if index.isMultiple(of: cancelledDivisor) {
                sendableQueue.value.cancel(handle: handle)
            }
        }

        // A request cancelled after its worker finished still succeeds, so
        // only the requests nobody cancelled must succeed; a cancelled one
        // ends either way.
        let uncancelled = Set(
            (0..<requestCount)
                .filter { !$0.isMultiple(of: cancelledDivisor) }
                .map { UInt64($0 + 1) })
        var completed: Set<UInt64> = []
        var cancelledUncancelled = 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !uncancelled.isSubset(of: completed), ContinuousClock.now < deadline {
            for result in queue.drain() {
                switch result.result {
                case .success(let image):
                    guard image.isValid,
                        image.width == 32,
                        image.height == 32
                    else {
                        queue.shutdown()
                        exit(2)
                    }
                    completed.insert(result.handle)
                case .failure(.cancellation):
                    if uncancelled.contains(result.handle) {
                        cancelledUncancelled += 1
                    }
                case .failure:
                    queue.shutdown()
                    exit(2)
                }
            }
            usleep(1_000)
        }
        queue.shutdown()

        let missing = uncancelled.subtracting(completed).count
        guard missing == 0,
            cancelledUncancelled == 0,
            wakeCounter.value > 0,
            !queue.hasWorkers
        else {
            print(
                "decode queue: \(missing) uncancelled requests incomplete, "
                    + "\(cancelledUncancelled) cancelled without a cancel, "
                    + "\(wakeCounter.value) wakes, workers remain: \(queue.hasWorkers)")
            exit(3)
        }
        guard
            exerciseQueueLifetimes(
                wakeSink: wakeCounter,
                pixels: pixels)
        else {
            exit(5)
        }
        exit(0)
    }

    private static func exerciseQueueLifetimes(
        wakeSink: WakeCounter,
        pixels: [UInt8]
    ) -> Bool {
        for iteration in 0..<128 {
            let workerCount =
                iteration.isMultiple(of: 8)
                ? 0
                : iteration.isMultiple(of: 2) ? 2 : 1
            let queue = ImageDecodeQueue(
                wakeSink: wakeSink,
                workerCount: workerCount)
            let source = ImageSource(
                content: .raw(
                    RawPixelBuffer(
                        width: 32,
                        height: 32,
                        order: .rgba,
                        pixels: pixels)))
            if workerCount == 0 {
                guard !queue.hasWorkers,
                    !queue.submit(
                        handle: UInt64(iteration + 1),
                        generation: 1,
                        source: source)
                else {
                    return false
                }
            } else {
                guard queue.hasWorkers,
                    queue.submit(
                        handle: UInt64(iteration + 1),
                        generation: 1,
                        source: source)
                else {
                    return false
                }
                if iteration.isMultiple(of: 3) {
                    queue.cancel(handle: UInt64(iteration + 1))
                }
            }
            queue.shutdown()
            guard !queue.hasWorkers else { return false }
        }
        return true
    }

    private static func exerciseRegistries() -> Bool {
        let iterations = 1_024

        let images = ImageStore()
        let imageSource = ImageSource(
            path: "/bitmeadow/tsan/image",
            maxWidth: 64,
            maxHeight: 64)
        let imageHandle = images.register(imageSource)
        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            let handle = images.register(imageSource)
            images.retain(handle)
            images.release(handle)
            _ = images.source(handle)
        }
        DispatchQueue.concurrentPerform(iterations: iterations + 1) { _ in
            images.release(imageHandle)
        }
        guard images.count == 0,
            images.takeMutations() == [.evict(handle: imageHandle)]
        else { return false }

        let effects = RuntimeEffectStore()
        let effectSource = RuntimeEffectSource(
            sksl: "half4 main() { return half4(1); }")
        let effectHandle = effects.register(effectSource)
        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            let handle = effects.register(effectSource)
            effects.retain(handle)
            effects.release(handle)
            _ = effects.source(handle)
        }
        DispatchQueue.concurrentPerform(iterations: iterations + 1) { _ in
            effects.release(effectHandle)
        }
        guard effects.count == 0,
            effects.takeEvictedHandles() == [effectHandle]
        else { return false }

        let snapshots = SnapshotService()
        let retired = RetiredTextures()
        DispatchQueue.concurrentPerform(iterations: iterations) { index in
            let handle = snapshots.reserve()
            snapshots.retain(handle)
            snapshots.fill(
                handle, with: TextureHandle(raw: UInt64(index + 1)), size: Bounds(w: 32, h: 32),
                retiringInto: retired)
            _ = snapshots.resolve(handle, in: retired)
            snapshots.release(handle)
            snapshots.release(handle)
        }
        guard snapshots.liveCount == 0,
            retired.take().map(\.raw).sorted() == (1...UInt64(iterations)).map({ $0 })
        else { return false }

        let paint = PaintContentStore()
        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            let handle = paint.register([], width: 32, height: 32)
            paint.retain(handle)
            _ = paint.content(handle)
            paint.release(handle)
            paint.release(handle)
        }
        guard paint.count == 0 else { return false }

        let host = SwiftResourceHost()
        DispatchQueue.concurrentPerform(iterations: iterations) { index in
            if index.isMultiple(of: 2) {
                host.invalidate()
            } else {
                _ = host.accepts(rawIdentity: host.identity.rawValue)
            }
            _ = SwiftResourceHost()
        }
        return !host.isLive
    }
}
