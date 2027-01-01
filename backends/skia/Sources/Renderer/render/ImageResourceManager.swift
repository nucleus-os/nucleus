internal import FrameExecution
internal import BitmeadowRendering
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

package enum RenderImageResidency: Sendable, Equatable {
    case unknown
    case pending
    case resident
    case failed
}

/// Render-thread owner for decode, bounded upload, residency, failure
/// diagnostics, dependency versions, and targeted output invalidation.
/// Completion draining and every Graphite value access occur on the owning
/// renderer thread; decoded RAII values cross only through the decode queue.
///
/// An upload is recorded, and fills its texture only when the recording that
/// carries it is submitted. The decoded image is kept until then, so an
/// upload whose recording is discarded is made again without another decode.
///
/// A picture that finds no room stays pending until there is some, and others
/// that fit go ahead of it. Only one that never fits, or that the device
/// cannot make, fails.
@safe final class ImageResourceManager {
    typealias UploadOperation =
        (bitmeadow.skia.RasterImage) -> MadeImage<SampledImage>

    /// Owns a resident image until replacement or renderer teardown.
    private struct Record {
        var resident: SampledImage?
        /// The storage of `resident`.
        var lease: ImageStorage.Lease?
        /// Whether the resident image is half-float extended sRGB.
        var isExtendedRange = false
    }

    private static let maximumCompletionDrainPerFrame = 16
    private static let maximumUploadsPerFrame = 4
    private static let maximumUploadBytesPerFrame = 64 * 1024 * 1024
    /// What decoded pictures without room may keep of the queue's credit. The
    /// rest is for pictures that may fit.
    private static let maximumAwaitingRoom = ImageDecodeQueue.Limits.maximumJobs / 2
    private static let maximumChargeAwaitingRoom =
        ImageDecodeQueue.Limits.maximumOutstandingBytes / 2

    private let decodeQueue: ImageDecodeQueue
    private let storage: ImageStorage
    // Handles only. The existing ledger owns each source. Replacement
    // and eviction remove the handle before changing its generation.
    private var waiting: [UInt64] = []
    /// Has the recording being made fill an image with a decoded one.
    var uploadOperation: UploadOperation
    private var records: [UInt64: Record] = [:]
    /// The resident pictures with no `SampledImage.native`.
    private(set) var withoutNative: Set<UInt64> = []
    private var deferredCompletions: [ImageDecodeCompletion] = []
    /// The decodes whose uploads no submitted recording carries yet, oldest
    /// first.
    private var unsubmittedUploads: [ImageDecodeCompletion] = []
    /// The decodes that found no room for their pictures. Each frame tries
    /// them first.
    private var awaitingRoom: [ImageDecodeCompletion] = []
    /// The pictures without room whose decodes were let go of, because those
    /// of others took all the credit there is for them. They are decoded again
    /// once the others found room.
    private var undecoded: [UInt64] = []
    private var ledger = ImageResidencyLedger()
    private(set) var failureCounts: [ImageDecodeFailure: UInt64] = [:]
    private(set) var totalFailureCount: UInt64 = 0

    init(
        decodeQueue: ImageDecodeQueue,
        storage: ImageStorage = ImageStorage(limits: .init(deviceBytes: 0)),
        uploadOperation: @escaping UploadOperation
    ) {
        self.decodeQueue = decodeQueue
        self.storage = storage
        self.uploadOperation = uploadOperation
    }

    var completionToFrameDemandNanoseconds: UInt64? {
        decodeQueue.completionToFrameDemandNanoseconds
    }

    /// Whether pictures wait for room. Nothing says when there is some, so a
    /// later frame has to try again.
    var lacksRoom: Bool { !awaitingRoom.isEmpty || !undecoded.isEmpty }

    func apply(_ mutations: [ImageStoreMutation]) {
        for mutation in mutations {
            switch mutation {
            case .retry(let handle):
                retry(handle: handle)
            case .replace(let handle, let source):
                replace(handle: handle, with: source)
            case .evict(let handle):
                evict(handle)
            }
        }
    }

    /// Inspect ready work without taking any upload credit from the next frame.
    /// Nil means pending work with no known consumer. An empty set means
    /// another frame already drained the work that signalled the host.
    func pendingConsumers() -> Set<UInt64>? {
        var handles = decodeQueue.completedHandles
        handles.append(contentsOf: deferredCompletions.map(\.handle))
        handles.append(contentsOf: waiting.prefix(Self.maximumCompletionDrainPerFrame))
        guard !handles.isEmpty else { return [] }
        let consumers = ledger.consumers(of: handles)
        return consumers.isEmpty ? nil : consumers
    }

    func outputRevision(_ outputID: UInt64) -> UInt64 {
        ledger.outputRevision(outputID)
    }

    func phase(for handle: UInt64) -> ImageResourcePhase? {
        ledger.phase(for: handle)
    }

    func failure(for handle: UInt64) -> ImageDecodeFailure? {
        ledger.failure(for: handle)
    }

    func residency(for handle: UInt64) -> RenderImageResidency {
        switch ledger.phase(for: handle) {
        case nil:
            .unknown
        case .registered?, .decoding?:
            .pending
        case .ready?:
            .resident
        case .failed?:
            .failed
        }
    }

    @discardableResult
    func registerNew(
        handle: UInt64,
        source: ImageSource
    ) -> Bool {
        guard ledger.registerNew(handle: handle, source: source)
        else { return false }
        records[handle] = Record(resident: nil)
        return true
    }

    @discardableResult
    func retry(handle: UInt64) -> Bool {
        guard ledger.phase(for: handle) != nil else { return false }
        cancelOutstanding(handle)
        dropResident(handle)
        return ledger.retry(handle) != nil
    }

    private func dropResident(_ handle: UInt64) {
        if let lease = records[handle]?.lease.take() { storage.release(lease) }
        records[handle]?.resident = nil
        withoutNative.remove(handle)
    }

    @discardableResult
    func replace(
        handle: UInt64,
        with source: ImageSource
    ) -> Bool {
        guard ledger.phase(for: handle) != nil else { return false }
        cancelOutstanding(handle)
        dropResident(handle)
        return ledger.replace(handle, with: source) != nil
    }

    /// The picture behind `handle`, for the recording being made to read. One
    /// not decoded yet is, for `outputID` to draw once it is there.
    func picture(
        handle: UInt64,
        source: ImageSource,
        outputID: UInt64
    ) -> SampledImage? {
        if ledger.phase(for: handle) == nil {
            guard registerNew(handle: handle, source: source)
            else { return nil }
        }
        guard ledger.source(for: handle) == source else {
            // Preserving a handle across source identity changes is an explicit
            // mutation. Never draw the prior resident image for mismatched data.
            cancelOutstanding(handle)
            dropResident(handle)
            _ = ledger.failCurrent(
                handle: handle,
                reason: .decodeFailure)
            recordFailure(.decodeFailure)
            return nil
        }

        ledger.consume(handle: handle, outputID: outputID)
        switch ledger.phase(for: handle)! {
        case .registered(let generation):
            guard
                ledger.beginDecoding(
                    handle: handle,
                    generation: generation)
            else { return nil }
            let result =
                waiting.isEmpty
                ? decodeQueue.admit(handle: handle, generation: generation, source: source)
                : .full
            switch result {
            case .accepted: break
            case .full where waiting.count < ImageDecodeQueue.Limits.maximumJobs:
                waiting.append(handle)
            case .full, .oversized, .unavailable:
                _ = finishFailure(
                    handle: handle,
                    generation: generation,
                    reason: result == .unavailable ? .decodeFailure : .limitExceeded)
            }
            return nil
        case .decoding, .failed:
            return nil
        case .ready:
            guard let resident = records[handle]?.resident, unsafe resident.image.isValid()
            else { return nil }
            if let lease = records[handle]?.lease { storage.read(lease) }
            return resident
        }
    }

    /// Whether `handle`'s resident image holds colors beyond sRGB.
    func isExtendedRange(handle: UInt64) -> Bool {
        records[handle]?.isExtendedRange ?? false
    }

    /// Process a bounded amount of terminal and upload work at the top of a
    /// frame. Stale completions are dropped by `(handle, generation)` identity;
    /// dropping a stale success releases its immutable raster image here.
    @discardableResult
    func drainCompletions() -> Set<UInt64> {
        // Deferred uploads already occupy this turn's completion budget.
        let remaining = Self.maximumCompletionDrainPerFrame - deferredCompletions.count
        if remaining > 0 {
            deferredCompletions.append(contentsOf: decodeQueue.takeForUpload(maxCount: remaining))
        }

        var changed: Set<UInt64> = []
        var uploads = 0
        var uploadBytes = 0
        var consumed = 0
        var chargeAwaitingRoom = 0
        let candidates =
            awaitingRoom + deferredCompletions.prefix(Self.maximumCompletionDrainPerFrame)
        let withoutRoom = awaitingRoom.count
        awaitingRoom.removeAll()

        // Completions are taken in order: the first upload over the frame's
        // budget ends the pass, and it and everything after it wait.
        drain: for completion in candidates {
            guard
                ledger.phase(for: completion.handle)?.generation
                    == completion.generation,
                case .decoding? = ledger.phase(for: completion.handle)
            else {
                decodeQueue.retire(completion)
                consumed += 1
                continue
            }

            switch completion.result {
            case .failure(let reason):
                decodeQueue.retire(completion)
                changed.formUnion(
                    finishFailure(
                        handle: completion.handle,
                        generation: completion.generation,
                        reason: reason))
                consumed += 1
            case .success(let decoded):
                let bytes = Int(clamping: decoded.image.pixelStorageBytes())
                let exceedsBudget =
                    uploads >= Self.maximumUploadsPerFrame
                    || (uploadBytes > 0
                        && (uploadBytes >= Self.maximumUploadBytesPerFrame
                            || bytes > Self.maximumUploadBytesPerFrame - uploadBytes))
                if exceedsBudget {
                    break drain
                }
                consumed += 1
                let adoption = Trace.beginZone("renderer.image_adoption")
                defer { adoption.end() }
                let made = storage.make(
                    .picture, bytes: UInt64(clamping: bytes), need: .required
                ) { uploadOperation(decoded.image) }
                switch made {
                case .made(let (resident, lease)):
                    dropResident(completion.handle)
                    records[completion.handle]?.resident = resident
                    if resident.native == nil { withoutNative.insert(completion.handle) }
                    records[completion.handle]?.lease = lease
                    records[completion.handle]?.isExtendedRange =
                        decoded.image.isExtendedRange()
                    unsubmittedUploads.append(completion)
                    changed.formUnion(
                        ledger.finishReady(
                            handle: completion.handle,
                            generation: completion.generation))
                    uploads += 1
                    uploadBytes += bytes
                case .unsupported:
                    decodeQueue.retire(completion)
                    changed.formUnion(
                        finishFailure(
                            handle: completion.handle,
                            generation: completion.generation,
                            reason: UInt64(clamping: bytes) > storage.limits.ceiling
                                ? .limitExceeded : .uploadFailure))
                case .unavailable:
                    let charge = decodeQueue.charge(of: completion)
                    if awaitingRoom.isEmpty
                        || awaitingRoom.count < Self.maximumAwaitingRoom
                            && charge <= Self.maximumChargeAwaitingRoom - chargeAwaitingRoom
                    {
                        awaitingRoom.append(completion)
                        chargeAwaitingRoom += charge
                    } else {
                        decodeQueue.retire(completion)
                        undecoded.append(completion.handle)
                    }
                }
            }
        }
        deferredCompletions.removeFirst(max(0, consumed - withoutRoom))
        // Those the budget kept from being tried again go on with the next
        // frame, as any other upload does.
        deferredCompletions.insert(
            contentsOf: candidates[..<withoutRoom].dropFirst(consumed), at: 0)
        if awaitingRoom.isEmpty {
            waiting += undecoded
            undecoded.removeAll()
        }
        var retry = false
        for _ in 0..<Self.maximumCompletionDrainPerFrame {
            guard let handle = waiting.first,
                case .decoding(let generation) = ledger.phase(for: handle),
                let source = ledger.source(for: handle)
            else { break }
            let result = decodeQueue.admit(handle: handle, generation: generation, source: source)
            if result == .full {
                retry = false
                break
            }
            waiting.removeFirst()
            if result != .accepted {
                changed.formUnion(
                    finishFailure(
                        handle: handle, generation: generation,
                        reason: result == .oversized ? .limitExceeded : .decodeFailure))
            }
            retry = !waiting.isEmpty
        }
        decodeQueue.rearmIfNeeded(deferred: retry || !deferredCompletions.isEmpty)
        return changed
    }

    /// A submitted recording carried every upload made so far: their
    /// textures are filled, and the decoded images are released.
    func recordingSubmitted() {
        for result in unsubmittedUploads { decodeQueue.retire(result) }
        if !unsubmittedUploads.isEmpty && !waiting.isEmpty {
            decodeQueue.rearmIfNeeded(deferred: true)
        }
        unsubmittedUploads.removeAll(keepingCapacity: true)
    }

    /// The recording that carried the uploads made since the last submitted
    /// one was discarded, so their textures hold nothing. Each image still
    /// showing that upload returns to awaiting it, ahead of newer decodes.
    /// While memory is short it awaits room instead: the recording may have
    /// come to nothing for lack of it, and would again at once. Returns the
    /// outputs that drew them.
    @discardableResult
    func recordingDiscarded() -> Set<UInt64> {
        var changed: Set<UInt64> = []
        var again: [ImageDecodeCompletion] = []
        var returnedCredit = false
        for upload in unsubmittedUploads {
            guard ledger.phase(for: upload.handle) == .ready(generation: upload.generation) else {
                decodeQueue.retire(upload)
                returnedCredit = true
                continue
            }
            dropResident(upload.handle)
            changed.formUnion(
                ledger.returnToDecoding(handle: upload.handle, generation: upload.generation))
            again.append(upload)
        }
        unsubmittedUploads.removeAll(keepingCapacity: true)
        let isWorthAFrame: Bool
        if storage.isShort {
            awaitingRoom.insert(contentsOf: again, at: 0)
            isWorthAFrame = returnedCredit && !waiting.isEmpty
        } else {
            deferredCompletions.insert(contentsOf: again, at: 0)
            isWorthAFrame = !again.isEmpty || !waiting.isEmpty
        }
        if isWorthAFrame { decodeQueue.rearmIfNeeded(deferred: true) }
        return changed
    }

    func dependencies(
        for handles: [UInt64]
    ) -> PaintImageDependencies {
        ledger.dependencies(for: handles)
    }

    func evict(_ handle: UInt64) {
        cancelOutstanding(handle)
        dropResident(handle)
        records[handle] = nil
        ledger.evict(handle)
    }

    func shutdown() {
        waiting.removeAll()
        undecoded.removeAll()
        decodeQueue.shutdown()
        deferredCompletions.removeAll()
        unsubmittedUploads.removeAll()
        awaitingRoom.removeAll()
        for handle in Array(records.keys) { dropResident(handle) }
        records.removeAll()
        ledger.removeAll()
    }

    private func cancelOutstanding(_ handle: UInt64) {
        waiting.removeAll { $0 == handle }
        undecoded.removeAll { $0 == handle }
        decodeQueue.cancel(handle: handle)
        let before = decodeQueue.outstanding
        for result in deferredCompletions + unsubmittedUploads + awaitingRoom
        where result.handle == handle {
            decodeQueue.retire(result)
        }
        deferredCompletions.removeAll { $0.handle == handle }
        unsubmittedUploads.removeAll { $0.handle == handle }
        awaitingRoom.removeAll { $0.handle == handle }
        if before != decodeQueue.outstanding && !waiting.isEmpty {
            decodeQueue.rearmIfNeeded(deferred: true)
        }
    }

    @discardableResult
    private func finishFailure(
        handle: UInt64,
        generation: UInt64,
        reason: ImageDecodeFailure
    ) -> Set<UInt64> {
        guard
            ledger.phase(for: handle)
                == .decoding(generation: generation)
        else { return [] }
        let changed = ledger.finishFailed(
            handle: handle,
            generation: generation,
            reason: reason)
        recordFailure(reason)
        return changed
    }

    private func recordFailure(_ reason: ImageDecodeFailure) {
        failureCounts[reason, default: 0] &+= 1
        totalFailureCount &+= 1
        Trace.plot(
            "swift.renderer.image_decode.failures",
            totalFailureCount)
    }

}
