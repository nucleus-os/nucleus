import Dispatch
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import FrameExecution
internal import BitmeadowRendering
import RenderModel
import SkiaGraphiteBridge
internal import BitmeadowSynchronization
import Testing

@testable import Renderer

@Suite struct ImageResourceManagerTests {
    private final class TestWakeSink: AsyncRenderWakeSink, Sendable {
        private let pending = Lock(false)
        nonisolated func signalRenderWork() { pending.withLock { $0 = true } }

        func claim() -> Bool {
            pending.withLock { state in
                defer { state = false }
                return state
            }
        }
    }

    private final class DecodeGate: @unchecked Sendable {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
    }

    private func rawSource(
        width: Int = 2,
        height: Int = 2,
        byte: UInt8 = 0x80
    ) -> ImageSource {
        ImageSource(
            content: .raw(
                RawPixelBuffer(
                    width: width,
                    height: height,
                    order: .rgba,
                    pixels: [UInt8](
                        repeating: byte,
                        count: width * height * 4))))
    }

    /// The returned C++ value owns its raster surface snapshot. The bridge
    /// retains no pointer into Swift storage.
    private func residentImage() -> bitmeadow.skia.Image {
        unsafe bitmeadow.skia.makeRasterSurface(1, 1).snapshotImage()
    }

    private func wait(
        for expected: ImageResourcePhase,
        handle: UInt64,
        manager: ImageResourceManager
    ) -> Bool {
        for _ in 0..<5_000 {
            manager.drainCompletions()
            if manager.phase(for: handle) == expected {
                return true
            }
            usleep(1_000)
        }
        return false
    }

    @Test func corruptSourceFailsOnceAcrossRepeatedDraws() {
        let decodeCount = Lock(0)
        let queue = ImageDecodeQueue(
            wakeSink: TestWakeSink(),
            decodeOperation: { _ in
                decodeCount.withLock { $0 += 1 }
                return .failure(.unsupportedFormat)
            })
        let manager = ImageResourceManager(
            decodeQueue: queue,
            uploadOperation: { _ in .unsupported })
        defer { manager.shutdown() }
        let corrupt = ImageSource(
            content: .encoded(bytes: [1, 2, 3]),
            maxWidth: 16,
            maxHeight: 16)

        let firstRequestIsPending =
            manager.picture(
                handle: 11,
                source: corrupt,
                outputID: 1) == nil
        #expect(firstRequestIsPending)
        #expect(
            wait(
                for: .failed(
                    generation: 1,
                    reason: .unsupportedFormat),
                handle: 11,
                manager: manager))

        for _ in 0..<100 {
            let repeatedRequestIsPending =
                manager.picture(
                    handle: 11,
                    source: corrupt,
                    outputID: 1) == nil
            #expect(repeatedRequestIsPending)
        }
        #expect(decodeCount.withLock { $0 } == 1)
        #expect(
            manager.failureCounts[.unsupportedFormat]
                == 1)
    }

    /// A picture larger than all that images may take fails without an upload.
    /// One that fits is still shown.
    @Test func aPictureThatNeverFitsFails() {
        let uploads = Lock(0)
        let storage = ImageStorage(limits: .init(budget: 8, ceiling: 8))
        let resident = unsafe residentImage()
        let manager = ImageResourceManager(
            decodeQueue: ImageDecodeQueue(wakeSink: TestWakeSink()), storage: storage,
            uploadOperation: { _ in
                uploads.withLock { $0 += 1 }
                return unsafe .made(SampledImage(resident))
            })
        defer { manager.shutdown() }
        for (handle, side) in [(11 as UInt64, 2), (12, 1)] {
            _ = manager.picture(
                handle: handle, source: rawSource(width: side, height: side), outputID: 1)
        }
        #expect(
            wait(
                for: .failed(generation: 1, reason: .limitExceeded), handle: 11, manager: manager))
        #expect(wait(for: .ready(generation: 1), handle: 12, manager: manager))
        #expect(uploads.withLock { $0 } == 1)
        #expect(storage.heldBytes == 4 && storage.refusals == 1)
        #expect(!manager.lacksRoom)
    }

    /// Images that take the room for a while keep a picture waiting. It does
    /// not fail, is not decoded again and lets one that fits go ahead. Nor
    /// does it ask for a frame: whoever polls says when to try again.
    @Test func aPictureWaitsForRoom() {
        let decodes = Lock(0)
        let uploads = Lock(0)
        let wake = TestWakeSink()
        let storage = ImageStorage(limits: .init(budget: 20, ceiling: 20))
        let manager = countingManager(
            decodes: decodes, uploads: uploads, wake: wake, storage: storage)
        defer { manager.shutdown() }

        _ = manager.picture(handle: 1, source: rawSource(byte: 1), outputID: 7)
        #expect(wait(for: .ready(generation: 1), handle: 1, manager: manager))
        storage.settle(submitted: 1)
        manager.recordingSubmitted()
        _ = manager.picture(handle: 2, source: rawSource(byte: 2), outputID: 7)
        _ = manager.picture(
            handle: 3, source: rawSource(width: 1, height: 1, byte: 3), outputID: 7)
        #expect(wait(for: .ready(generation: 1), handle: 3, manager: manager))
        storage.settle(submitted: 2)
        manager.recordingSubmitted()
        #expect(manager.residency(for: 2) == .pending && manager.lacksRoom)

        // The first picture goes, but the device still reads it.
        manager.evict(1)
        _ = wake.claim()
        #expect(manager.drainCompletions().isEmpty)
        #expect(manager.lacksRoom && !wake.claim())

        storage.finished(through: 2)
        #expect(manager.drainCompletions() == [7])
        #expect(manager.residency(for: 2) == .resident && !manager.lacksRoom)
        #expect(decodes.withLock { $0 } == 3 && uploads.withLock { $0 } == 3)
        #expect(manager.totalFailureCount == 0)
    }

    /// Decodes that wait for room leave the others half the credit. A picture
    /// whose decode did not get to wait is decoded again, and none fails.
    @Test func picturesWithoutRoomLeaveCreditForOthers() throws {
        let queue = ImageDecodeQueue(wakeSink: TestWakeSink()) { _ in
            ImageDecodeQueue.decodeRaw(
                ImageSource(
                    content: .raw(
                        RawPixelBuffer(width: 1, height: 1, order: .rgba, pixels: [0, 0, 0, 255]))))
        }
        let storage = ImageStorage(limits: .init(budget: 4, ceiling: 4))
        let image = unsafe residentImage()
        let manager = ImageResourceManager(
            decodeQueue: queue, storage: storage,
            uploadOperation: { _ in unsafe .made(SampledImage(image)) })
        defer { manager.shutdown() }
        let other = try #require(storage.admit(.composition, bytes: 4, need: .required))

        // Each reserves half the credit.
        let large = ImageSource(path: "", maxWidth: 8192, maxHeight: 4096)
        for handle: UInt64 in 1...3 {
            _ = manager.picture(handle: handle, source: large, outputID: 1)
        }
        for _ in 0..<5_000 where storage.refusals < 3 || queue.outstanding > 1 {
            manager.drainCompletions()
            usleep(1_000)
        }
        #expect(queue.outstanding == 1 && manager.lacksRoom)

        storage.release(other)
        for handle: UInt64 in 1...3 {
            storage.settle(submitted: handle)
            manager.recordingSubmitted()
            storage.finished(through: handle)
            #expect(wait(for: .ready(generation: 1), handle: handle, manager: manager))
            manager.evict(handle)
        }
        #expect(!manager.lacksRoom && manager.totalFailureCount == 0)
        #expect(queue.reservedBytes == 0)
    }

    /// A recording that came to nothing for lack of memory would do so again
    /// at once, so its uploads wait to be asked for.
    @Test func aDiscardForLackOfMemoryAsksForNoFrame() {
        let decodes = Lock(0)
        let uploads = Lock(0)
        let wake = TestWakeSink()
        let storage = ImageStorage(limits: .init(deviceBytes: 0))
        let manager = countingManager(
            decodes: decodes, uploads: uploads, wake: wake, storage: storage)
        defer { manager.shutdown() }

        _ = manager.picture(handle: 1, source: rawSource(), outputID: 7)
        #expect(wait(for: .ready(generation: 1), handle: 1, manager: manager))
        _ = wake.claim()
        storage.deviceRefused()
        #expect(manager.recordingDiscarded() == [7])
        #expect(manager.lacksRoom && !wake.claim())

        #expect(manager.drainCompletions() == [7])
        #expect(manager.residency(for: 1) == .resident && !manager.lacksRoom)
        #expect(decodes.withLock { $0 } == 1 && uploads.withLock { $0 } == 2)
    }

    @Test func explicitRetryCanTransitionFailureToReady() {
        let decodeCount = Lock(0)
        let valid = rawSource()
        let queue = ImageDecodeQueue(
            wakeSink: TestWakeSink(),
            decodeOperation: { source in
                let attempt = decodeCount.withLock {
                    $0 += 1
                    return $0
                }
                return attempt == 1
                    ? .failure(.decodeFailure)
                    : ImageDecodeQueue.decode(source)
            })
        let image = unsafe residentImage()
        let manager = ImageResourceManager(
            decodeQueue: queue,
            uploadOperation: { _ in unsafe .made(SampledImage(image)) })
        defer { manager.shutdown() }

        _ = manager.picture(handle: 12, source: valid, outputID: 1)
        #expect(
            wait(
                for: .failed(
                    generation: 1,
                    reason: .decodeFailure),
                handle: 12,
                manager: manager))
        #expect(manager.retry(handle: 12))
        _ = manager.picture(handle: 12, source: valid, outputID: 1)
        #expect(
            wait(
                for: .ready(generation: 2),
                handle: 12,
                manager: manager))
        let retryImageIsValid =
            unsafe manager.picture(
                handle: 12,
                source: valid,
                outputID: 1)?.image.isValid() == true
        #expect(retryImageIsValid)
        #expect(decodeCount.withLock { $0 } == 2)
    }

    @Test func replacementRejectsBlockedOldCompletion() {
        let gate = DecodeGate()
        let old = rawSource(width: 8, height: 8, byte: 1)
        let new = rawSource(width: 3, height: 5, byte: 2)
        let queue = ImageDecodeQueue(
            wakeSink: TestWakeSink(),
            workerCount: 2,
            decodeOperation: { source in
                if source == old {
                    gate.entered.signal()
                    gate.release.wait()
                }
                return ImageDecodeQueue.decode(source)
            })
        let image = unsafe residentImage()
        let manager = ImageResourceManager(
            decodeQueue: queue,
            uploadOperation: { _ in unsafe .made(SampledImage(image)) })
        defer {
            gate.release.signal()
            manager.shutdown()
        }

        _ = manager.picture(handle: 13, source: old, outputID: 1)
        #expect(gate.entered.wait(timeout: .now() + 2) == .success)
        #expect(manager.replace(handle: 13, with: new))
        _ = manager.picture(handle: 13, source: new, outputID: 1)
        #expect(
            wait(
                for: .ready(generation: 2),
                handle: 13,
                manager: manager))
        gate.release.signal()
        for _ in 0..<100 {
            manager.drainCompletions()
            usleep(1_000)
        }
        #expect(
            manager.phase(for: 13)
                == .ready(generation: 2))
    }

    @Test func evictionDuringDecodeCannotInstallResidentImage() {
        let gate = DecodeGate()
        let source = rawSource()
        let queue = ImageDecodeQueue(
            wakeSink: TestWakeSink(),
            decodeOperation: { source in
                gate.entered.signal()
                gate.release.wait()
                return ImageDecodeQueue.decode(source)
            })
        let image = unsafe residentImage()
        let manager = ImageResourceManager(
            decodeQueue: queue,
            uploadOperation: { _ in unsafe .made(SampledImage(image)) })
        defer {
            gate.release.signal()
            manager.shutdown()
        }

        _ = manager.picture(handle: 14, source: source, outputID: 1)
        #expect(gate.entered.wait(timeout: .now() + 2) == .success)
        manager.evict(14)
        gate.release.signal()
        for _ in 0..<100 {
            manager.drainCompletions()
            usleep(1_000)
        }
        #expect(manager.phase(for: 14) == nil)
        #expect(manager.residency(for: 14) == .unknown)
    }

    @Test func rebuildingAViewUsesOwnedPixelsAndStopsAtEviction() {
        let reads = Lock<[ImageSource]>([])
        let queue = ImageDecodeQueue(
            wakeSink: TestWakeSink(), workerCount: 1,
            decodeOperation: { source in
                reads.withLock { $0.append(source) }
                return ImageDecodeQueue.decode(source)
            })
        let manager = ImageResourceManager(
            decodeQueue: queue,
            uploadOperation: { _ in
                unsafe .made(SampledImage(bitmeadow.skia.makeRasterSurface(2, 2).snapshotImage()))
            })
        defer { manager.shutdown() }
        var producer = [UInt8](repeating: 0x80, count: 16)
        let held = ImageSource(
            content: .raw(
                RawPixelBuffer(width: 2, height: 2, order: .rgba, pixels: producer)))
        _ = manager.picture(handle: 8, source: held, outputID: 1)
        #expect(wait(for: .ready(generation: 1), handle: 8, manager: manager))
        let old = manager.picture(handle: 8, source: held, outputID: 1)
        producer[0] = 0
        #expect(manager.retry(handle: 8))
        _ = manager.picture(handle: 8, source: held, outputID: 2)
        #expect(wait(for: .ready(generation: 2), handle: 8, manager: manager))
        let replacement = manager.picture(handle: 8, source: held, outputID: 2)
        let bothValid =
            unsafe old?.image.isValid() == true && replacement?.image.isValid() == true
        #expect(bothValid)
        manager.evict(8)
        #expect(!manager.retry(handle: 8))
        #expect(reads.withLock { $0 } == [held, held])
    }

    /// Straight BGRA in padded rows, the last without its padding: the upload
    /// receives each pixel as premultiplied RGBA and none of the padding.
    @Test func aRawBufferReachesTheUploadAsPremultipliedRGBA() {
        let uploaded = Lock<[UInt8]>([])
        let queue = ImageDecodeQueue(wakeSink: TestWakeSink(), workerCount: 1)
        let manager = ImageResourceManager(
            decodeQueue: queue,
            uploadOperation: { raster in
                var pixels = [UInt8](repeating: 0xAA, count: 24)
                var span = pixels.mutableSpan
                let read =
                    raster.width() == 2 && raster.height() == 3
                    && raster.readPixelsRGBA(&span, 8)
                uploaded.withLock { $0 = read ? pixels : [] }
                return unsafe .made(
                    SampledImage(bitmeadow.skia.makeRasterSurface(2, 3).snapshotImage()))
            })
        defer { manager.shutdown() }
        let source = ImageSource(
            content: .raw(
                RawPixelBuffer(
                    width: 2, height: 3, rowStride: 12, order: .bgra,
                    pixels: [
                        30, 20, 10, 255, 200, 100, 50, 128, 9, 9, 9, 9,
                        0, 0, 255, 255, 255, 255, 255, 0, 9, 9, 9, 9,
                        128, 128, 128, 128, 1, 2, 3, 255,
                    ])))
        _ = manager.picture(handle: 9, source: source, outputID: 1)
        #expect(wait(for: .ready(generation: 1), handle: 9, manager: manager))
        #expect(
            uploaded.withLock { $0 } == [
                10, 20, 30, 255, 25, 50, 100, 128,
                255, 0, 0, 255, 0, 0, 0, 0,
                64, 64, 64, 128, 3, 2, 1, 255,
            ])
    }

    @Test func excessDemandFailsOnceAndEvictedWaitersNeverDecode() throws {
        let queue = ImageDecodeQueue(wakeSink: TestWakeSink()) { _ in .failure(.decodeFailure) }
        let manager = ImageResourceManager(
            decodeQueue: queue, uploadOperation: { _ in .unsupported })
        defer { manager.shutdown() }
        let source = ImageSource(path: "", maxWidth: 8192, maxHeight: 4096)
        let last = UInt64(ImageDecodeQueue.Limits.maximumJobs + 2)
        for handle in 1...last {
            _ = manager.picture(handle: handle, source: source, outputID: 1)
            #expect(manager.failure(for: handle) == nil)
        }
        for _ in 0..<2 {
            _ = manager.picture(handle: last + 1, source: source, outputID: 1)
        }
        #expect(manager.failure(for: last + 1) == .limitExceeded)
        #expect(manager.totalFailureCount == 1)
        for handle in 3...last { manager.evict(handle) }
        try #require(
            wait(for: .failed(generation: 1, reason: .decodeFailure), handle: 2, manager: manager))
        #expect(queue.reservedBytes == 0)
        #expect(manager.totalFailureCount == 3)
    }

    @Test func decodeCreditSurvivesDiscardAndReturnsOnSubmission() throws {
        let wake = TestWakeSink()
        let queue = ImageDecodeQueue(wakeSink: wake) { _ in
            ImageDecodeQueue.decodeRaw(
                ImageSource(
                    content: .raw(
                        RawPixelBuffer(width: 1, height: 1, order: .rgba, pixels: [0, 0, 0, 255]))))
        }
        let image = unsafe residentImage()
        let manager = ImageResourceManager(
            decodeQueue: queue, uploadOperation: { _ in unsafe .made(SampledImage(image)) })
        defer { manager.shutdown() }
        // Reserve two maximum half-float outputs without allocating them.
        let large = ImageSource(path: "", maxWidth: 8192, maxHeight: 4096)
        for handle: UInt64 in 1...3 {
            _ = manager.picture(handle: handle, source: large, outputID: 1)
        }
        #expect(queue.reservedBytes == ImageDecodeQueue.Limits.maximumOutstandingBytes)
        #expect(queue.outstanding == 2)
        try #require(wait(for: .ready(generation: 1), handle: 2, manager: manager))
        #expect(manager.phase(for: 3) == .decoding(generation: 1))
        manager.recordingDiscarded()
        #expect(queue.outstanding == 2)
        manager.drainCompletions()
        _ = wake.claim()
        manager.recordingSubmitted()
        #expect(wake.claim())
        #expect(queue.reservedBytes == 0)
        try #require(wait(for: .ready(generation: 1), handle: 3, manager: manager))
        manager.evict(3)
        #expect(queue.outstanding == 0)
        #expect(queue.reservedBytes == 0)
    }

    @Test func uploadWorkIsBoundedAndReadyDrawDoesNotDecode() throws {
        let decodeCount = Lock(0)
        let uploadCount = Lock(0)
        let wake = TestWakeSink()
        let queue = ImageDecodeQueue(
            wakeSink: wake,
            workerCount: 2,
            decodeOperation: { source in
                decodeCount.withLock { $0 += 1 }
                return ImageDecodeQueue.decode(source)
            })
        let image = unsafe residentImage()
        let manager = ImageResourceManager(
            decodeQueue: queue,
            uploadOperation: { _ in
                uploadCount.withLock { $0 += 1 }
                return unsafe .made(SampledImage(image))
            })
        defer { manager.shutdown() }

        let sources = (1...21).map {
            rawSource(byte: UInt8($0))
        }
        for (index, source) in sources.enumerated() {
            for output: UInt64 in [1, 2] {
                _ = manager.picture(
                    handle: UInt64(index + 1), source: source, outputID: output)
            }
        }
        for _ in 0..<5_000
        where decodeCount.withLock({ $0 }) < sources.count {
            usleep(1_000)
        }

        // A static scene has no animation to drive another drain. Require
        // each additional frame to be requested by the production path.
        for _ in 0..<sources.count {
            let before = uploadCount.withLock { $0 }
            if before == sources.count { break }
            var requested = wake.claim()
            for _ in 0..<2_000 where !requested {
                usleep(1_000)
                requested = wake.claim()
            }
            try #require(requested)
            #expect(manager.pendingConsumers() == [1, 2])
            manager.drainCompletions()
            #expect(uploadCount.withLock { $0 } - before <= 4)
            manager.recordingSubmitted()
        }
        #expect(uploadCount.withLock { $0 } == sources.count)
        #expect(manager.pendingConsumers() == [])
        let beforeDraw = decodeCount.withLock { $0 }
        let readyImageIsValid =
            unsafe manager.picture(
                handle: 1,
                source: sources[0],
                outputID: 1)?.image.isValid() == true
        #expect(readyImageIsValid)
        #expect(decodeCount.withLock { $0 } == beforeDraw)
    }

    /// A manager whose decodes and uploads are counted.
    private func countingManager(
        decodes: Lock<Int>, uploads: Lock<Int>, wake: TestWakeSink = TestWakeSink(),
        storage: ImageStorage = ImageStorage(limits: .init(deviceBytes: 0))
    ) -> ImageResourceManager {
        let image = unsafe residentImage()
        return ImageResourceManager(
            decodeQueue: ImageDecodeQueue(
                wakeSink: wake, workerCount: 1,
                decodeOperation: { source in
                    decodes.withLock { $0 += 1 }
                    if case .encoded = source.content { return .failure(.unsupportedFormat) }
                    return ImageDecodeQueue.decode(source)
                }),
            storage: storage,
            uploadOperation: { _ in
                uploads.withLock { $0 += 1 }
                return unsafe .made(SampledImage(image))
            })
    }

    @Test func anUploadWhoseRecordingIsDiscardedIsMadeAgainWithoutDecoding() {
        let decodes = Lock(0)
        let uploads = Lock(0)
        let manager = countingManager(decodes: decodes, uploads: uploads)
        defer { manager.shutdown() }
        let source = rawSource()

        _ = manager.picture(handle: 3, source: source, outputID: 7)
        #expect(wait(for: .ready(generation: 1), handle: 3, manager: manager))
        let drawn = manager.outputRevision(7)

        // The upload never ran: the image is not resident, and what drew it
        // draws again.
        #expect(manager.recordingDiscarded() == [7])
        #expect(manager.residency(for: 3) == .pending)
        #expect(manager.outputRevision(7) > drawn)
        let unfilledTextureIsWithheld =
            manager.picture(handle: 3, source: source, outputID: 7) == nil
        #expect(unfilledTextureIsWithheld)

        #expect(manager.drainCompletions() == [7])
        #expect(manager.phase(for: 3) == .ready(generation: 1))
        let uploadedAgain =
            unsafe manager.picture(handle: 3, source: source, outputID: 7)?.image.isValid()
            == true
        #expect(uploadedAgain)
        #expect(uploads.withLock { $0 } == 2)
        #expect(decodes.withLock { $0 } == 1)
    }

    @Test func aSubmittedRecordingsUploadsOutliveALaterDiscard() {
        let decodes = Lock(0)
        let uploads = Lock(0)
        let manager = countingManager(decodes: decodes, uploads: uploads)
        defer { manager.shutdown() }
        let source = rawSource()

        _ = manager.picture(handle: 3, source: source, outputID: 7)
        #expect(wait(for: .ready(generation: 1), handle: 3, manager: manager))
        manager.recordingSubmitted()

        #expect(manager.recordingDiscarded().isEmpty)
        #expect(manager.residency(for: 3) == .resident)
        manager.drainCompletions()
        #expect(uploads.withLock { $0 } == 1)
    }

    /// An image that left, or changed, after its upload was recorded owes
    /// that upload nothing when the recording is discarded.
    @Test func aDiscardUploadsOnlyWhatIsStillShown() {
        let decodes = Lock(0)
        let uploads = Lock(0)
        let manager = countingManager(decodes: decodes, uploads: uploads)
        defer { manager.shutdown() }

        for handle: UInt64 in [1, 2, 3] {
            _ = manager.picture(
                handle: handle, source: rawSource(byte: UInt8(handle)), outputID: 7)
            #expect(wait(for: .ready(generation: 1), handle: handle, manager: manager))
        }
        manager.evict(1)
        #expect(manager.retry(handle: 2))
        #expect(manager.replace(handle: 3, with: rawSource(byte: 9)))
        #expect(manager.recordingDiscarded().isEmpty)
        #expect(manager.drainCompletions().isEmpty)

        #expect(manager.phase(for: 1) == nil)
        #expect(manager.phase(for: 2) == .registered(generation: 2))
        #expect(manager.phase(for: 3) == .registered(generation: 2))
        #expect(uploads.withLock { $0 } == 3)
        #expect(decodes.withLock { $0 } == 3)
    }

    /// Uploads made again take their place in the frame's budget ahead of
    /// newer decodes.
    @Test func uploadsMadeAgainAreBoundedPerFrame() {
        let decodes = Lock(0)
        let uploads = Lock(0)
        let manager = countingManager(decodes: decodes, uploads: uploads)
        defer { manager.shutdown() }

        let handles = Array(UInt64(1)...6)
        for handle in handles {
            _ = manager.picture(
                handle: handle, source: rawSource(byte: UInt8(handle)), outputID: 7)
        }
        for handle in handles {
            #expect(wait(for: .ready(generation: 1), handle: handle, manager: manager))
        }
        #expect(uploads.withLock { $0 } == 6)

        manager.recordingDiscarded()
        manager.drainCompletions()
        #expect(uploads.withLock { $0 } == 10)
        #expect(handles.filter { manager.residency(for: $0) == .resident }.count == 4)
        manager.drainCompletions()
        #expect(uploads.withLock { $0 } == 12)
        #expect(handles.allSatisfy { manager.residency(for: $0) == .resident })
        #expect(decodes.withLock { $0 } == 6)
    }

    /// The upload that does not fit in a frame waits for the next one, and
    /// so does every completion behind it.
    @Test func anUploadOverTheFramesBudgetIsKeptWithEverythingBehindIt() {
        let uploads = Lock(0)
        let gate = DecodeGate()
        let last = rawSource(byte: 0xFF)
        let image = unsafe residentImage()
        // One worker decodes in order and publishes each completion before
        // it starts the next decode.
        let manager = ImageResourceManager(
            decodeQueue: ImageDecodeQueue(
                wakeSink: TestWakeSink(), workerCount: 1,
                decodeOperation: { source in
                    if source == last {
                        gate.entered.signal()
                        gate.release.wait()
                    }
                    if case .encoded = source.content { return .failure(.unsupportedFormat) }
                    return ImageDecodeQueue.decode(source)
                }),
            uploadOperation: { _ in
                uploads.withLock { $0 += 1 }
                return unsafe .made(SampledImage(image))
            })
        defer {
            gate.release.signal()
            manager.shutdown()
        }

        // Five decodes finish, then one fails, before any is drained.
        let handles = Array(UInt64(1)...5)
        for handle in handles {
            _ = manager.picture(
                handle: handle, source: rawSource(byte: UInt8(handle)), outputID: 7)
        }
        _ = manager.picture(
            handle: 6, source: ImageSource(content: .encoded(bytes: [1, 2, 3])), outputID: 7)
        _ = manager.picture(handle: 7, source: last, outputID: 7)
        #expect(gate.entered.wait(timeout: .now() + 5) == .success)

        manager.drainCompletions()
        #expect(uploads.withLock { $0 } == 4)
        #expect(manager.residency(for: 6) == .pending)
        manager.drainCompletions()
        #expect(uploads.withLock { $0 } == 5)
        #expect(handles.allSatisfy { manager.residency(for: $0) == .resident })
        #expect(manager.residency(for: 6) == .failed)
    }
}
