package import FrameExecution
package import BitmeadowRendering
package import RenderModel
import SkiaGraphiteBridge
import Tracy
import TimeConversion

#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif

/// Owns an immutable, CPU-backed raster value. The decoder finishes all writes
/// before publishing it, and consumers only query dimensions or move it into a
/// render-thread upload, so concurrent mutation is impossible.
@safe package struct DecodedImage: @unchecked Sendable {
    package var image: bitmeadow.skia.RasterImage

    package var isValid: Bool { image.isValid() }
    package var width: Int32 { image.width() }
    package var height: Int32 { image.height() }
}

/// Sendability derives from `DecodedImage`'s immutable-pixel contract; failure
/// values and generation metadata are ordinary value types.
package struct ImageDecodeCompletion: Sendable {
    package var handle: UInt64
    package var generation: UInt64
    package var result: Result<DecodedImage, ImageDecodeFailure>
}

package struct ImageMetadata: Sendable, Equatable {
    package var width: Int32
    package var height: Int32
    package var isVector: Bool
}

/// A generation-aware eager-decode queue.
///
/// Workers return one typed terminal completion for every job they start or
/// cancel. No encoded object crosses back to the render thread: success owns
/// immutable CPU pixels and upload remains an explicitly budgeted render-owner
/// operation.
package final class ImageDecodeQueue {
    package typealias DecodeOperation =
        @Sendable (ImageSource) -> Result<DecodedImage, ImageDecodeFailure>

    private struct JobKey: Hashable, Sendable {
        var handle: UInt64
        var generation: UInt64
    }

    // The condition protects job state and completion publication. Workers
    // decode and call the wake sink only after releasing that lock.
    private final class WorkerState: @unchecked Sendable {
        private struct Request: Sendable {
            var key: JobKey
            var source: ImageSource
        }

        private var pending: [Request] = []
        private var runningJobs: Set<JobKey> = []
        private var reservations: [JobKey: (bytes: Int, start: ContinuousClock.Instant)] = [:]
        private var reservedBytes = 0
        private var cancelledJobs: Set<JobKey> = []
        private var completed: [ImageDecodeCompletion] = []
        private var running = true
        private var latestCompletionToFrameDemandNs: UInt64?

        private let synchronization = BlockingSynchronization()
        private let wakeSink: any AsyncRenderWakeSink
        private let decodeOperation: DecodeOperation
        private let clock = ContinuousClock()

        init(
            wakeSink: any AsyncRenderWakeSink,
            decodeOperation: @escaping DecodeOperation
        ) {
            self.wakeSink = wakeSink
            self.decodeOperation = decodeOperation
        }

        func submit(key: JobKey, source: ImageSource, bytes: Int) -> Admission {
            var superseded: Request?
            defer { withExtendedLifetime(superseded) {} }
            let (accepted, shouldWake) = synchronization.withLock { () -> (Admission, Bool) in
                guard running, reservations[key] == nil else { return (.unavailable, false) }
                guard reservations.count < Limits.maximumJobs,
                    bytes <= Limits.maximumOutstandingBytes - reservedBytes
                else { return (.full, false) }
                reservations[key] = (bytes, .now)
                reservedBytes += bytes

                // A newer generation supersedes only non-started work. Running
                // work completes normally and is rejected as stale by its owner.
                let shouldWake = cancelPending(key.handle, releasing: &superseded)
                pending.append(Request(key: key, source: source))
                synchronization.signal()
                return (.accepted, shouldWake)
            }
            if shouldWake {
                signalCompletion()
            }
            return accepted
        }

        func usage(age: Bool = false) -> (jobs: Int, bytes: Int, oldest: ContinuousClock.Instant?) {
            synchronization.withLock {
                (
                    reservations.count, reservedBytes,
                    age ? reservations.values.lazy.map(\.start).min() : nil
                )
            }
        }

        func charge(of result: ImageDecodeCompletion) -> Int {
            let key = JobKey(handle: result.handle, generation: result.generation)
            return synchronization.withLock { reservations[key]?.bytes ?? 0 }
        }

        func retire(_ result: ImageDecodeCompletion) {
            let key = JobKey(handle: result.handle, generation: result.generation)
            synchronization.withLock {
                guard let charge = reservations.removeValue(forKey: key) else {
                    preconditionFailure("retired an unreserved decode")
                }
                reservedBytes -= charge.bytes
            }
        }

        func completedHandles() -> [UInt64] {
            synchronization.withLock { completed.map(\.handle) }
        }

        func drain(maxCount: Int) -> [ImageDecodeCompletion] {
            synchronization.withLock {
                guard maxCount > 0, !completed.isEmpty else { return [] }
                let count = min(maxCount, completed.count)
                let results = Array(completed.prefix(count))
                completed.removeFirst(count)
                return results
            }
        }

        func rearmIfNeeded(deferred: Bool) {
            // If empty, the next publisher observes an empty queue and
            // wakes us. Running jobs alone are not runnable frame work.
            if synchronization.withLock({ running && (deferred || !completed.isEmpty) }) {
                wakeSink.signalRenderWork()
            }
        }

        // A submit supersedes the previous pending generation, so there
        // can be only one queued request for a handle.
        private func cancelPending(_ handle: UInt64, releasing: inout Request?) -> Bool {
            guard let index = pending.firstIndex(where: { $0.key.handle == handle })
            else { return false }
            let request = pending.remove(at: index)
            // Never run a source's final release under the worker condition.
            releasing = request
            return appendCompletion(key: request.key, result: .failure(.cancellation))
        }

        func cancel(handle: UInt64) {
            var cancelled: Request?
            defer { withExtendedLifetime(cancelled) {} }
            let shouldWake = synchronization.withLock {
                let shouldWake = cancelPending(handle, releasing: &cancelled)
                for key in runningJobs where key.handle == handle {
                    cancelledJobs.insert(key)
                }
                return shouldWake
            }
            if shouldWake {
                signalCompletion()
            }
        }

        func stop() -> Bool {
            var cancelled: [Request] = []
            defer { withExtendedLifetime(cancelled) {} }
            return synchronization.withLock {
                guard running else { return false }
                running = false
                for request in pending {
                    _ = appendCompletion(key: request.key, result: .failure(.cancellation))
                }
                swap(&cancelled, &pending)
                cancelledJobs.formUnion(runningJobs)
                synchronization.broadcast()
                return true
            }
        }

        func completionToFrameDemandNanoseconds() -> UInt64? {
            synchronization.withLock {
                latestCompletionToFrameDemandNs
            }
        }

        func workerLoop() {
            while true {
                synchronization.lock()
                while running && pending.isEmpty {
                    synchronization.wait()
                }
                guard running else {
                    synchronization.unlock()
                    return
                }
                let request = pending.removeFirst()
                runningJobs.insert(request.key)
                synchronization.unlock()

                let decoded = decodeOperation(request.source)
                // A JPEG's auxiliary raster can have independent dimensions.
                // Measure both immutable spans outside the queue lock.
                let storage: Int?
                if case .success(let image) = decoded {
                    storage = Int(clamping: image.image.pixelStorageBytes())
                } else {
                    storage = nil
                }

                let shouldWake = synchronization.withLock {
                    runningJobs.remove(request.key)
                    let terminal: Result<DecodedImage, ImageDecodeFailure>
                    if cancelledJobs.remove(request.key) != nil {
                        terminal = .failure(.cancellation)
                    } else if let storage, storage == 0 {
                        terminal = .failure(.decodeFailure)
                    } else if let storage, !chargeRaster(storage, key: request.key) {
                        terminal = .failure(.limitExceeded)
                    } else {
                        terminal = decoded
                    }
                    return appendCompletion(
                        key: request.key,
                        result: terminal) && running
                }
                if shouldWake {
                    signalCompletion()
                }
            }
        }

        // The source leaves the worker after decode. Retain at least the
        // admission charge until retirement, even on cancellation.
        private func chargeRaster(_ bytes: Int, key: JobKey) -> Bool {
            guard let charge = reservations[key] else { return false }
            guard bytes > charge.bytes else { return true }
            let extra = bytes - charge.bytes
            guard extra <= Limits.maximumOutstandingBytes - reservedBytes else { return false }
            reservations[key] = (bytes, charge.start)
            reservedBytes += extra
            return true
        }

        private func appendCompletion(
            key: JobKey,
            result: Result<DecodedImage, ImageDecodeFailure>
        ) -> Bool {
            let wasEmpty = completed.isEmpty
            completed.append(
                ImageDecodeCompletion(
                    handle: key.handle,
                    generation: key.generation,
                    result: result))
            return wasEmpty
        }

        private func signalCompletion() {
            let completionInstant = clock.now
            wakeSink.signalRenderWork()
            let latency = saturatingNanoseconds(completionInstant.duration(to: clock.now))
            synchronization.withLock {
                latestCompletionToFrameDemandNs = latency
            }
            Trace.plot(
                "swift.renderer.image_decode.completion_to_frame_demand_ns",
                latency)
        }

    }

    /// The queue joins each worker once before releasing its state.
    @safe private struct WorkerThread {
        #if os(Windows)
        private let handle: HANDLE
        #else
        private let handle: pthread_t
        #endif

        /// Start a worker that runs the decode loop of the `WorkerState`
        /// retained at `retainedState`, taking over that retain. Returns nil,
        /// leaving the retain with the caller, when no thread starts.
        static func start(retainedState: UnsafeMutableRawPointer) -> WorkerThread? {
            #if os(Windows)
            guard
                let thread = unsafe CreateThread(
                    nil, 0,
                    { pointer in
                        unsafe ImageDecodeQueue.WorkerThread.run(retainedState: pointer)
                        return 0
                    }, retainedState, 0, nil)
            else { return nil }
            return unsafe WorkerThread(handle: thread)
            #elseif canImport(Darwin)
            var thread: pthread_t?
            let created = unsafe pthread_create(
                &thread, nil,
                { pointer in
                    unsafe ImageDecodeQueue.WorkerThread.run(retainedState: pointer)
                    return nil
                }, unsafe retainedState)
            guard created == 0, let thread = unsafe thread else { return nil }
            return unsafe WorkerThread(handle: thread)
            #else
            var thread = pthread_t()
            let created = unsafe pthread_create(
                &thread, nil,
                { pointer in
                    unsafe ImageDecodeQueue.WorkerThread.run(retainedState: pointer)
                    return nil
                }, unsafe retainedState)
            guard created == 0 else { return nil }
            return WorkerThread(handle: thread)
            #endif
        }

        private static func run(retainedState pointer: UnsafeMutableRawPointer?) {
            let state = unsafe Unmanaged<WorkerState>
                .fromOpaque(pointer!)
                .takeRetainedValue()
            state.workerLoop()
        }

        func join() {
            #if os(Windows)
            let result = unsafe WaitForSingleObject(handle, INFINITE)
            precondition(result == WAIT_OBJECT_0)
            unsafe CloseHandle(handle)
            #elseif canImport(Darwin)
            unsafe pthread_join(handle, nil)
            #else
            pthread_join(handle, nil)
            #endif
        }
    }

    private var state: WorkerState?
    private var workers: [WorkerThread] = []
    var reservedBytes: Int { state?.usage().bytes ?? 0 }
    var outstanding: Int { state?.usage().jobs ?? 0 }
    enum Admission: Equatable { case accepted, full, oversized, unavailable }

    private func reservationBytes(_ source: ImageSource) -> Int? {
        let input: Int
        var width = Int(source.maxWidth)
        var height = Int(source.maxHeight)
        var pixelBytes = 8
        switch source.content {
        case .raw(let buffer):
            input = buffer.pixels.count
            width = buffer.width
            height = buffer.height
            pixelBytes = 4
        case .file(let path): input = path.utf8.count
        case .encoded(let bytes): input = bytes.count
        }
        guard input <= Limits.maximumDecodedBytes else { return nil }
        // Invalid dimensions fail before allocating a raster. Keep the
        // decoder's typed error and reserve a terminal slot in that case.
        guard Self.validatedDimensions(width: width, height: height, bytesPerPixel: 4) != nil
        else { return input }
        return input + min(Limits.maximumDecodedBytes, width * height * pixelBytes)
    }

    package init(
        wakeSink: any AsyncRenderWakeSink,
        workerCount: Int = 1,
        decodeOperation: @escaping DecodeOperation
    ) {
        let state = WorkerState(
            wakeSink: wakeSink,
            decodeOperation: decodeOperation)
        self.state = state
        for _ in 0..<max(0, workerCount) {
            let retainedState =
                unsafe Unmanaged.passRetained(state).toOpaque()
            if let worker = unsafe WorkerThread.start(retainedState: retainedState) {
                workers.append(worker)
            } else {
                unsafe Unmanaged<WorkerState>
                    .fromOpaque(retainedState)
                    .release()
            }
        }
    }

    deinit {
        shutdown()
    }

    var completedHandles: [UInt64] { state?.completedHandles() ?? [] }

    package var hasWorkers: Bool { !workers.isEmpty }

    package var completionToFrameDemandNanoseconds: UInt64? {
        state?.completionToFrameDemandNanoseconds()
    }

    @discardableResult
    package func submit(
        handle: UInt64,
        generation: UInt64,
        source: ImageSource
    ) -> Bool {
        admit(handle: handle, generation: generation, source: source) == .accepted
    }

    func admit(handle: UInt64, generation: UInt64, source: ImageSource) -> Admission {
        let key = JobKey(handle: handle, generation: generation)
        guard hasWorkers, let state, handle != 0, generation != 0
        else { return .unavailable }
        guard let bytes = reservationBytes(source) else { return .oversized }
        return state.submit(key: key, source: source, bytes: bytes)
    }

    package func drain(
        maxCount: Int = .max
    ) -> [ImageDecodeCompletion] {
        let results = takeForUpload(maxCount: maxCount)
        for result in results { retire(result) }
        return results
    }

    func takeForUpload(maxCount: Int) -> [ImageDecodeCompletion] {
        if Trace.enabled, let usage = state?.usage(age: true), let oldest = usage.oldest {
            Trace.plot(
                "swift.renderer.decode.oldest_ns", saturatingNanoseconds(oldest.duration(to: .now)))
            Trace.plot("swift.renderer.decode.jobs", Int64(usage.jobs))
            Trace.plot("swift.renderer.decode.reserved_bytes", Int64(usage.bytes))
        }
        return state?.drain(maxCount: maxCount) ?? []
    }

    /// The bytes `result` keeps of the credit until it is retired.
    func charge(of result: ImageDecodeCompletion) -> Int { state?.charge(of: result) ?? 0 }

    func retire(_ result: ImageDecodeCompletion) {
        state?.retire(result)
    }

    package func cancel(handle: UInt64) {
        state?.cancel(handle: handle)
    }

    func rearmIfNeeded(deferred: Bool) {
        state?.rearmIfNeeded(deferred: deferred)
    }

    /// Stop accepting work and return terminal cancellations for every
    /// outstanding job after workers have exited.
    @discardableResult
    package func shutdown() -> [ImageDecodeCompletion] {
        guard let state, state.stop() else { return [] }
        for worker in workers {
            worker.join()
        }
        workers.removeAll()
        let terminalCompletions = state.drain(maxCount: .max)
        self.state = nil
        return terminalCompletions
    }

    static func decodeRaw(
        _ source: ImageSource
    ) -> Result<DecodedImage, ImageDecodeFailure> {
        guard case .raw(let buffer) = source.content else {
            return .failure(.unsupportedFormat)
        }
        guard buffer.width > 0, buffer.height > 0 else {
            return .failure(.invalidDimensions)
        }
        guard
            validatedDimensions(
                width: buffer.width,
                height: buffer.height,
                bytesPerPixel: 4) != nil
        else { return .failure(.limitExceeded) }
        // The conversion writes the memory the image then owns: the decoded
        // pixels exist once.
        guard let image = buffer.rasterImage() else { return .failure(.decodeFailure) }
        return .success(DecodedImage(image: image))
    }

    enum Limits {
        static let maximumJobs = 256
        static let maximumOutstandingBytes = 512 * 1024 * 1024
        static let maximumEncodedBytes = 64 * 1024 * 1024
        static let maximumDimension = 32_768
        static let maximumPixels = 64_000_000
        static let maximumDecodedBytes = 256 * 1024 * 1024
    }

    static func validatedDimensions(
        width: Int,
        height: Int,
        bytesPerPixel: Int
    ) -> (width: Int32, height: Int32)? {
        guard width > 0, height > 0,
            width <= Limits.maximumDimension,
            height <= Limits.maximumDimension
        else { return nil }
        let pixels = width.multipliedReportingOverflow(by: height)
        guard !pixels.overflow,
            pixels.partialValue <= Limits.maximumPixels
        else { return nil }
        let bytes = pixels.partialValue.multipliedReportingOverflow(
            by: bytesPerPixel)
        guard !bytes.overflow,
            bytes.partialValue <= Limits.maximumDecodedBytes
        else { return nil }
        return (Int32(width), Int32(height))
    }
}
