// The Metal render GPU: the system device, one command queue, and the Graphite
// context over them. Graphite submits each recording on that queue; a frame that
// targets a `CAMetalLayer` drawable presents it through a command buffer
// committed on the same queue after Graphite's submission, so presentation is
// ordered behind the frame's GPU work.

#if canImport(Metal)
package import Metal
package import NucleusRenderer
import NucleusSkiaGraphiteBridge
package import QuartzCore

/// The image one Metal frame records into: a render-target texture, and the
/// drawable it belongs to when the target is a `CAMetalLayer` drawable. The
/// presentation backend owns both and lends them for one frame.
package struct MetalFrameTarget {
    package var texture: any MTLTexture
    package var drawable: (any CAMetalDrawable)?
    /// Whether the drawable's layer presents with the Core Animation
    /// transaction (`presentsWithTransaction`). Such a drawable presents from
    /// the calling thread once the frame's work is scheduled, so it appears in
    /// the same transaction as the window change that caused it.
    package var presentsWithTransaction: Bool

    package init(
        texture: any MTLTexture,
        drawable: (any CAMetalDrawable)? = nil,
        presentsWithTransaction: Bool = false
    ) {
        self.texture = texture
        self.drawable = drawable
        self.presentsWithTransaction = presentsWithTransaction
    }
}

/// One producer frame a client surface displays: a texture rendered on the
/// renderer's device, and the shared event that orders it. Composition samples
/// the texture only after `event` reaches `readyValue`; once the last composition
/// that sampled it completes, the renderer signals `releaseValue`, after which
/// the producer may write the texture again.
package struct MetalClientImage {
    package var texture: any MTLTexture
    package var event: any MTLSharedEvent
    package var readyValue: UInt64
    package var releaseValue: UInt64

    package init(
        texture: any MTLTexture, event: any MTLSharedEvent,
        readyValue: UInt64, releaseValue: UInt64
    ) {
        self.texture = texture
        self.event = event
        self.readyValue = readyValue
        self.releaseValue = releaseValue
    }

    /// Hand the texture back to its producer. Events only move forward, so a
    /// release that completes after a later one leaves the later value.
    fileprivate func release() {
        if event.signaledValue < releaseValue {
            event.signaledValue = releaseValue
        }
    }
}

/// The Metal device every Apple renderer records on.
///
/// Main-actor isolation serializes the C++ RAII context value and the client
/// texture tables. Graphite's context retains the device and queue, so they
/// outlive it.
@MainActor
@safe package final class MetalRenderGPU: RenderGPU {
    package typealias FrameTarget = MetalFrameTarget
    package typealias ClientImage = MetalClientImage

    package let device: any MTLDevice
    /// The queue Graphite submits on; drawable presentation and completion
    /// markers commit here so they order behind Graphite's work.
    package let queue: any MTLCommandQueue
    package private(set) var graphiteContext: nucleus.skia.GraphiteContext

    /// Client frames currently displayed, keyed by client surface id. The registry
    /// samples their Graphite wraps; these references keep the textures alive.
    private var clientImages: [UInt64: MetalClientImage] = [:]
    /// Replaced client frames kept alive, and unreleased to their producers,
    /// until the submission that last sampled them completes.
    private var retiredClientImages:
        [(serial: UInt64, releaseID: UInt64, image: MetalClientImage)] = []

    /// Bring up Graphite on `device`. Nucleus requires an Apple7-family GPU
    /// with Metal 3; bring-up fails on anything older.
    package init?(device: any MTLDevice) {
        guard device.supportsFamily(.apple7), device.supportsFamily(.metal3),
            let queue = device.makeCommandQueue()
        else { return nil }
        let context = unsafe Self.makeGraphiteContext(device: device, queue: queue)
        guard unsafe context.isValid() else { return nil }
        self.device = device
        self.queue = queue
        unsafe graphiteContext = context
    }

    private static func makeGraphiteContext(
        device: any MTLDevice, queue: any MTLCommandQueue
    ) -> nucleus.skia.GraphiteContext {
        var descriptor = unsafe nucleus.skia.MetalContextDescriptor()
        unsafe descriptor.device = UnsafeRawPointer(
            Unmanaged.passUnretained(device as AnyObject).toOpaque())
        unsafe descriptor.queue = UnsafeRawPointer(
            Unmanaged.passUnretained(queue as AnyObject).toOpaque())
        return unsafe nucleus.skia.makeGraphiteMetalContext(descriptor)
    }

    package func recreateGraphiteContext() -> Bool {
        unsafe graphiteContext = unsafe Self.makeGraphiteContext(device: device, queue: queue)
        return unsafe graphiteContext.isValid()
    }

    /// The façade descriptor for a borrowed texture. The façade never retains
    /// the texture; the caller keeps it alive while a wrap is in use.
    private static func describe(
        _ texture: any MTLTexture, hasAlpha: Bool
    ) -> nucleus.skia.MetalTextureDescriptor {
        var descriptor = unsafe nucleus.skia.MetalTextureDescriptor()
        unsafe descriptor.texture = UnsafeRawPointer(
            Unmanaged.passUnretained(texture as AnyObject).toOpaque())
        unsafe descriptor.width = Int32(clamping: texture.width)
        unsafe descriptor.height = Int32(clamping: texture.height)
        unsafe descriptor.pixelFormat = UInt64(texture.pixelFormat.rawValue)
        unsafe descriptor.hasAlpha = hasAlpha
        return unsafe descriptor
    }

    // MARK: - Frame targets and submission

    package func makeSurface(
        for target: MetalFrameTarget,
        recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Surface? {
        let surface = unsafe recorder.wrapBackendSurface(
            Self.describe(target.texture, hasAlpha: true))
        return unsafe surface.isValid() ? surface : nil
    }

    package func submit(
        _ recording: nucleus.skia.Recording,
        into target: MetalFrameTarget,
        surface: nucleus.skia.Surface,
        waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        let result = unsafe submitWaiting(
            recording, onClientSurfaces: clientSurfaceIDs, submissionSerial: submissionSerial)
        // Graphite committed the frame's command buffers on `queue` inside
        // `submitAsync`; the presenting buffer commits after them.
        if result.isOk(), let drawable = target.drawable,
            let presentation = queue.makeCommandBuffer()
        {
            if target.presentsWithTransaction {
                // The queue schedules in order, so this buffer being scheduled
                // means the frame's work is too; the drawable then presents in
                // the caller's Core Animation transaction.
                presentation.commit()
                presentation.waitUntilScheduled()
                drawable.present()
            } else {
                presentation.present(drawable)
                presentation.commit()
            }
        }
        return result
    }

    package func submitOffscreen(
        _ recording: nucleus.skia.Recording,
        waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        unsafe submitWaiting(
            recording, onClientSurfaces: clientSurfaceIDs, submissionSerial: submissionSerial)
    }

    /// Submit `recording` so its GPU work starts only after the frames of
    /// `clientSurfaceIDs`, the sampled surfaces still pending, are ready.
    private func submitWaiting(
        _ recording: nucleus.skia.Recording,
        onClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        var waits: [nucleus.skia.MetalEventWait] = unsafe []
        unsafe waits.reserveCapacity(clientSurfaceIDs.count)
        for id in clientSurfaceIDs {
            guard let image = clientImages[id] else { continue }
            var wait = unsafe nucleus.skia.MetalEventWait()
            unsafe wait.event = UnsafeRawPointer(
                Unmanaged.passUnretained(image.event as AnyObject).toOpaque())
            unsafe wait.value = image.readyValue
            unsafe waits.append(wait)
        }
        // The borrowed events stay alive in `clientImages` across the call.
        return unsafe graphiteContext.submitWaitingOnEvents(
            recording, waits.span, submissionSerial)
    }

    // MARK: - Client surfaces

    /// Whether the surface's frame is not yet ready, so the composition that
    /// samples it must wait on the GPU. Event values only move forward, so a
    /// frame seen ready here stays ready and needs no wait.
    package func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool {
        guard let image = clientImages[clientSurfaceID] else { return false }
        return image.event.signaledValue < image.readyValue
    }

    /// Metal compositions wait on a client's shared event value, never on a
    /// held acquire object, so there is nothing to drop.
    package func discardPendingAcquire(forClientSurface clientSurfaceID: UInt64) {}

    /// Metal clients render textures on the renderer's device. Nothing stages
    /// pixels for upload.
    package func makeClientStaging(byteCount: Int) -> (any ClientStaging)? { nil }

    package func stageClientUpload(
        _ upload: ClientUpload,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? { nil }

    package func submitClientUploads() -> Bool { true }

    package func importClientImage(
        _ image: MetalClientImage,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        // Metal may hand back a distinct object for the same device, so the
        // registry id is the identity. A shared event need not report its
        // device, so only the texture is checked here.
        guard image.texture.device.registryID == device.registryID else { return nil }
        let wrapped = unsafe recorder.wrapBackendImage(
            Self.describe(image.texture, hasAlpha: true))
        guard unsafe wrapped.isValid() else { return nil }
        retireClientImage(forClientSurface: clientSurfaceID, at: previousRetirementSerial)
        clientImages[clientSurfaceID] = image
        return unsafe wrapped
    }

    package func retireClientImage(
        forClientSurface clientSurfaceID: UInt64,
        at submissionSerial: UInt64
    ) {
        guard let image = clientImages.removeValue(forKey: clientSurfaceID) else { return }
        retiredClientImages.append((submissionSerial, clientSurfaceID, image))
    }

    package func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64) {
        retireClientImage(forClientSurface: clientSurfaceID, at: submissionSerial)
    }

    /// Whether a replaced client frame still awaits the completion that
    /// releases it to its producer.
    package var hasRetiredClientImages: Bool { !retiredClientImages.isEmpty }

    package func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64] {
        var releasedIDs: [UInt64] = []
        // In retirement order, so one surface's releases signal in the order
        // its frames were replaced.
        retiredClientImages.removeAll { retired in
            guard
                ClientResourceRetirement(submissionSerial: retired.serial)
                    .isComplete(completedSubmissionSerial: completedSerial)
            else { return false }
            retired.image.release()
            releasedIDs.append(retired.releaseID)
            return true
        }
        return releasedIDs
    }

    /// Release every frame to its producer. The caller has waited for the GPU,
    /// so no composition can still sample them.
    package func releaseAllClientResources() -> [UInt64] {
        for retired in retiredClientImages { retired.image.release() }
        for image in clientImages.values { image.release() }
        clientImages.removeAll()
        let releasedIDs = retiredClientImages.map(\.releaseID)
        retiredClientImages.removeAll()
        return releasedIDs
    }

    /// Commit an empty command buffer and wait for it: the queue executes in
    /// order, so its completion means every earlier submission completed.
    package func waitForIdle() {
        guard let marker = queue.makeCommandBuffer() else { return }
        marker.commit()
        marker.waitUntilCompleted()
    }

    /// Waits for the queue, then hands every client frame back to its
    /// producer: no composition can still sample them. The context releases
    /// after them.
    isolated deinit {
        waitForIdle()
        _ = releaseAllClientResources()
    }
}
#endif
