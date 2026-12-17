internal import NucleusRendering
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
@safe final class ImageResourceManager {
    typealias UploadOperation =
        (nucleus.skia.RasterImage) -> nucleus.skia.Image?

    /// Owns a resident Graphite image until replacement or renderer teardown.
    @safe private struct Record {
        var resident: nucleus.skia.Image?
        /// Whether the resident image is half-float extended sRGB.
        var isExtendedRange = false
    }

    private static let maximumCompletionDrainPerFrame = 16
    private static let maximumUploadsPerFrame = 4
    private static let maximumUploadBytesPerFrame = 64 * 1024 * 1024

    private let decodeQueue: ImageDecodeQueue
    private let uploadOperation: UploadOperation
    private var records: [UInt64: Record] = [:]
    private var deferredCompletions: [ImageDecodeCompletion] = []
    /// The decodes whose uploads no submitted recording carries yet, oldest
    /// first.
    private var unsubmittedUploads: [ImageDecodeCompletion] = []
    private var ledger = ImageResidencyLedger()
    private(set) var failureCounts: [ImageDecodeFailure: UInt64] = [:]
    private(set) var totalFailureCount: UInt64 = 0

    init(
        recorder: nucleus.skia.Recorder,
        decodeQueue: ImageDecodeQueue
    ) {
        self.decodeQueue = decodeQueue
        unsafe self.uploadOperation = { decoded in
            let resident = unsafe recorder.makeTextureImage(decoded)
            return unsafe resident.isValid() ? resident : nil
        }
    }

    init(
        decodeQueue: ImageDecodeQueue,
        uploadOperation: @escaping UploadOperation
    ) {
        self.decodeQueue = decodeQueue
        unsafe self.uploadOperation = uploadOperation
    }

    var completionToFrameDemandNanoseconds: UInt64? {
        decodeQueue.completionToFrameDemandNanoseconds
    }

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
        unsafe records[handle] = Record(resident: nil)
        return true
    }

    @discardableResult
    func retry(handle: UInt64) -> Bool {
        guard ledger.phase(for: handle) != nil else { return false }
        cancelOutstanding(handle)
        unsafe records[handle]?.resident = nil
        return ledger.retry(handle) != nil
    }

    @discardableResult
    func replace(
        handle: UInt64,
        with source: ImageSource
    ) -> Bool {
        guard ledger.phase(for: handle) != nil else { return false }
        cancelOutstanding(handle)
        unsafe records[handle]?.resident = nil
        return ledger.replace(handle, with: source) != nil
    }

    func image(
        handle: UInt64,
        source: ImageSource,
        outputID: UInt64
    ) -> nucleus.skia.Image? {
        if ledger.phase(for: handle) == nil {
            guard registerNew(handle: handle, source: source)
            else { return nil }
        }
        guard ledger.source(for: handle) == source else {
            // Preserving a handle across source identity changes is an explicit
            // mutation. Never draw the prior resident image for mismatched data.
            cancelOutstanding(handle)
            unsafe records[handle]?.resident = nil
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
            guard
                decodeQueue.submit(
                    handle: handle,
                    generation: generation,
                    source: source)
            else {
                _ = finishFailure(
                    handle: handle,
                    generation: generation,
                    reason: .decodeFailure)
                return nil
            }
            return nil
        case .decoding, .failed:
            return nil
        case .ready:
            guard let resident = unsafe records[handle]?.resident,
                unsafe resident.isValid()
            else { return nil }
            return unsafe resident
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
            deferredCompletions.append(contentsOf: decodeQueue.drain(maxCount: remaining))
        }

        var changed: Set<UInt64> = []
        var uploads = 0
        var uploadBytes = 0
        var consumed = 0

        // Completions are taken in order: the first upload over the frame's
        // budget ends the pass, and it and everything after it wait.
        drain: for completion in deferredCompletions.prefix(Self.maximumCompletionDrainPerFrame) {
            guard
                ledger.phase(for: completion.handle)?.generation
                    == completion.generation,
                case .decoding? = ledger.phase(for: completion.handle)
            else {
                consumed += 1
                continue
            }

            switch completion.result {
            case .failure(let reason):
                changed.formUnion(
                    finishFailure(
                        handle: completion.handle,
                        generation: completion.generation,
                        reason: reason))
                consumed += 1
            case .success(let decoded):
                let bytes = decodedByteCount(decoded)
                let exceedsBudget =
                    uploads >= Self.maximumUploadsPerFrame
                    || (uploadBytes > 0
                        && (uploadBytes >= Self.maximumUploadBytesPerFrame
                            || bytes > Self.maximumUploadBytesPerFrame - uploadBytes))
                if exceedsBudget {
                    break drain
                }
                if let resident = unsafe uploadOperation(decoded.image),
                    unsafe resident.isValid()
                {
                    unsafe records[completion.handle]?.resident = resident
                    records[completion.handle]?.isExtendedRange =
                        decoded.image.isExtendedRange()
                    unsubmittedUploads.append(completion)
                    changed.formUnion(
                        ledger.finishReady(
                            handle: completion.handle,
                            generation: completion.generation))
                } else {
                    changed.formUnion(
                        finishFailure(
                            handle: completion.handle,
                            generation: completion.generation,
                            reason: .uploadFailure))
                }
                uploads += 1
                uploadBytes += bytes
                consumed += 1
            }
        }
        if consumed > 0 {
            deferredCompletions.removeFirst(consumed)
        }
        decodeQueue.rearmIfNeeded(deferred: !deferredCompletions.isEmpty)
        return changed
    }

    /// A submitted recording carried every upload made so far: their
    /// textures are filled, and the decoded images are released.
    func recordingSubmitted() {
        unsubmittedUploads.removeAll(keepingCapacity: true)
    }

    /// The recording that carried the uploads made since the last submitted
    /// one was discarded, so their textures hold nothing. Each image still
    /// showing that upload returns to awaiting it, ahead of newer decodes.
    /// Returns the outputs that drew them.
    @discardableResult
    func recordingDiscarded() -> Set<UInt64> {
        var changed: Set<UInt64> = []
        var again: [ImageDecodeCompletion] = []
        for upload in unsubmittedUploads
        where ledger.phase(for: upload.handle) == .ready(generation: upload.generation) {
            unsafe records[upload.handle]?.resident = nil
            changed.formUnion(
                ledger.returnToDecoding(handle: upload.handle, generation: upload.generation))
            again.append(upload)
        }
        unsubmittedUploads.removeAll(keepingCapacity: true)
        deferredCompletions.insert(contentsOf: again, at: 0)
        return changed
    }

    func dependencies(
        for handles: [UInt64]
    ) -> PaintImageDependencies {
        ledger.dependencies(for: handles)
    }

    func evict(_ handle: UInt64) {
        cancelOutstanding(handle)
        records[handle] = nil
        ledger.evict(handle)
    }

    func shutdown() {
        decodeQueue.shutdown()
        deferredCompletions.removeAll()
        unsubmittedUploads.removeAll()
        records.removeAll()
        ledger.removeAll()
    }

    private func cancelOutstanding(_ handle: UInt64) {
        decodeQueue.cancel(handle: handle)
        deferredCompletions.removeAll { $0.handle == handle }
        unsubmittedUploads.removeAll { $0.handle == handle }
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

    private func decodedByteCount(_ decoded: DecodedImage) -> Int {
        let pixels = Int(decoded.width).multipliedReportingOverflow(
            by: Int(decoded.height))
        guard !pixels.overflow else { return Int.max }
        let bytes = pixels.partialValue.multipliedReportingOverflow(
            by: decoded.image.isExtendedRange() ? 8 : 4)
        return bytes.overflow ? Int.max : bytes.partialValue
    }
}
