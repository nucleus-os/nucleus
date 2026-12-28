internal import NucleusRendering

#if canImport(Metal)
internal import Dispatch
package import Metal
internal import Renderer
import SkiaGraphiteBridge

package struct MetalFrameTarget {
    package let texture: any MTLTexture
    /// Shows a window's drawable, whose texture this is. Nil for an image that
    /// no display takes.
    package let presentation: (any MetalPresentation)?

    package init(texture: any MTLTexture, presentation: (any MetalPresentation)? = nil) {
        self.texture = texture
        self.presentation = presentation
    }
}

/// What a window gives a frame that draws into its drawable. Whoever draws the
/// frame presents it, with the last commands that touch the drawable.
package protocol MetalPresentation: AnyObject {
    /// Call `completed` once with whether the GPU completed the frame, from any
    /// thread.
    typealias Admission = (drawable: any MTLDrawable, completed: @Sendable (Bool) -> Void)

    /// Keeps every drawable of the window in memory for the commands that use
    /// it. Graphite's queue does so itself.
    var residency: any MTLResidencySet { get }

    /// Take the frame, whose commands are complete and committed right after.
    /// Nil when the window no longer takes the drawable, and then nothing is
    /// committed.
    func admit() -> Admission?
}

/// One producer frame a client surface displays: a texture rendered on the
/// renderer's device, and the shared event that orders it. Composition samples
/// the texture only after `event` reaches `readyValue`; once the last composition
/// that sampled it completes, the renderer signals `releaseValue`, after which
/// the producer may write the texture again.
/// The producer transfers exclusive texture use through the shared event.
/// Metal does not declare its texture protocol Sendable.
package struct MetalClientImage: @unchecked Sendable {
    package let texture: any MTLTexture
    package let event: any MTLSharedEvent
    package let readyValue: UInt64
    package let releaseValue: UInt64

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
    ///
    /// A frame replaced before any composition can come back while its producer
    /// is still drawing it. Releasing it then would let the producer's own
    /// ready signal move the event back, so the release waits for that signal.
    package func release() {
        guard event.signaledValue < readyValue else { return signalRelease() }
        event.notify(.shared(), atValue: readyValue) { _, _ in signalRelease() }
    }

    private func signalRelease() {
        if event.signaledValue < releaseValue {
            event.signaledValue = releaseValue
        }
    }
}

/// The Metal device every Apple renderer records on.
///
/// It belongs to its core's owner, which serializes the C++ RAII context value
/// and the client texture tables. Graphite's context retains the device and
/// queue, so they outlive it.
@safe
package final class MetalRenderGPU:
    RenderDevice, GraphiteDrawing, GraphiteImageExchange
{
    package typealias FrameTarget = MetalFrameTarget
    package typealias ClientImage = MetalClientImage

    package let device: any MTLDevice
    /// The queue Graphite submits on. What follows Graphite's own frames, such
    /// as presenting them, commits here to order behind them.
    package let graphiteQueue: any MTLCommandQueue
    package private(set) var graphiteContext: nucleus.skia.GraphiteContext

    /// Reaches the serial of each painting that a composer reads on a queue of
    /// its own.
    private let paintings: any MTLSharedEvent
    private var lastPainting: UInt64 = 0
    /// Wait up to some milliseconds for the queue a composer runs its frames
    /// on, and tell whether it is idle.
    package var isCompositionIdle: ((Int) -> Bool)?

    /// Client frames currently displayed, keyed by client surface id. The registry
    /// samples their Graphite wraps; these references keep the textures alive.
    private var clientImages: [UInt64: MetalClientImage] = [:]
    /// Replaced client frames kept alive, and unreleased to their producers,
    /// until the submission that last sampled them completes.
    private var retiredClientImages:
        [(serial: UInt64, releaseID: UInt64, image: MetalClientImage)] = []

    /// Bring up Graphite on `device`. Nucleus requires an Apple7-family GPU
    /// with Metal 4; bring-up fails on anything older.
    package init?(device: any MTLDevice) {
        guard device.supportsFamily(.apple7), device.supportsFamily(.metal4),
            let queue = device.makeCommandQueue(), let paintings = device.makeSharedEvent()
        else { return nil }
        let context = unsafe Self.makeGraphiteContext(device: device, queue: queue)
        guard unsafe context.isValid() else { return nil }
        self.device = device
        graphiteQueue = queue
        self.paintings = paintings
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
        unsafe graphiteContext = unsafe Self.makeGraphiteContext(
            device: device, queue: graphiteQueue)
        return unsafe graphiteContext.isValid()
    }

    package var isDeviceLost: Bool { unsafe graphiteContext.isDeviceLost() }

    package var memoryBytes: UInt64 { device.recommendedMaxWorkingSetSize }

    package var memoryAllocations: UInt32 { .max }

    package var sharesSystemMemory: Bool { device.hasUnifiedMemory }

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
        unsafe submitWaiting(
            recording, onClientSurfaces: clientSurfaceIDs, submissionSerial: submissionSerial)
    }

    package static var handsOverCopies: Bool { false }

    package func handOver(
        _ copy: nucleus.skia.Surface, recording: nucleus.skia.Recording,
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        nucleus.skia.SubmissionResult()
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
        var waits: [nucleus.skia.MetalEventPoint] = unsafe []
        unsafe waits.reserveCapacity(clientSurfaceIDs.count)
        for id in clientSurfaceIDs {
            guard let image = clientImages[id] else { continue }
            unsafe waits.append(Self.describe(image.event, image.readyValue))
        }
        // The borrowed events stay alive in `clientImages` across the call.
        return unsafe graphiteContext.submitWithEvents(
            recording, waits.span, nucleus.skia.MetalEventPoint(), submissionSerial)
    }

    // MARK: - Paintings for a composer

    private static func describe(
        _ event: any MTLSharedEvent, _ value: UInt64
    ) -> nucleus.skia.MetalEventPoint {
        var point = unsafe nucleus.skia.MetalEventPoint()
        unsafe point.event = UnsafeRawPointer(
            Unmanaged.passUnretained(event as AnyObject).toOpaque())
        unsafe point.value = value
        return unsafe point
    }

    /// Submit what Graphite painted for a composer to read. It starts after
    /// `composition`, whose frames can still read what this paints over.
    package func submitPainting(
        _ recording: nucleus.skia.Recording, as serial: UInt64,
        after composition: (event: any MTLSharedEvent, value: UInt64)?
    ) -> nucleus.skia.SubmissionResult {
        var waits: [nucleus.skia.MetalEventPoint] = unsafe []
        if let composition, composition.event.signaledValue < composition.value {
            unsafe waits.append(Self.describe(composition.event, composition.value))
        }
        // `composition` and `paintings` hold the borrowed events meanwhile.
        let result = unsafe graphiteContext.submitWithEvents(
            recording, waits.span, Self.describe(paintings, serial), serial)
        if result.isOk() { lastPainting = serial }
        return result
    }

    /// What a composer that reads the paintings submitted so far has to wait
    /// for. Nil once Graphite has finished them all.
    package var unfinishedPaintings: (event: any MTLSharedEvent, value: UInt64)? {
        paintings.signaledValue < lastPainting ? (paintings, lastPainting) : nil
    }

    /// Graphite is done with every submission up to `serial`. One the GPU
    /// stopped never signals, and a composer would wait for it forever.
    package func settlePaintings(through serial: UInt64) {
        let value = min(serial, lastPainting)
        if paintings.signaledValue < value { paintings.signaledValue = value }
    }

    // MARK: - Client surfaces

    /// The texture and its acquire point travel together. Retirement stays
    /// here and follows the core's last submitted serial on this queue.
    package func composerClient(_ id: UInt64) -> MetalClientImage? { clientImages[id] }

    /// Whether the surface's frame is not yet ready, so the composition that
    /// samples it must wait on the GPU. Event values only move forward, so a
    /// frame seen ready here stays ready and needs no wait.
    package func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool {
        guard let image = clientImages[clientSurfaceID] else { return false }
        return image.event.signaledValue < image.readyValue
    }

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
        // Shutting down also retires the current import. Return one credit
        // per image, including repeated imports of the same surface.
        let releasedIDs = retiredClientImages.map(\.releaseID) + clientImages.keys
        clientImages.removeAll()
        retiredClientImages.removeAll()
        return releasedIDs
    }

    func wrapClientSurfaces(for recorder: nucleus.skia.Recorder) -> [ClientSurfaceWrap] {
        clientImages.compactMap { id, image in
            let wrapped = unsafe recorder.wrapBackendImage(
                Self.describe(image.texture, hasAlpha: true))
            guard unsafe wrapped.isValid() else { return nil }
            return unsafe ClientSurfaceWrap(
                clientSurfaceID: id, image: wrapped, width: Int32(image.texture.width),
                height: Int32(image.texture.height))
        }
    }

    /// Commit an empty command buffer and wait for it: the queue executes in
    /// order, so its completion means every earlier submission completed. Then
    /// wait for the composer, which reads what they painted.
    package func waitForIdle() {
        guard let marker = graphiteQueue.makeCommandBuffer() else { return }
        let finished = DispatchSemaphore(value: 0)
        marker.addCompletedHandler { _ in finished.signal() }
        marker.commit()
        // A painting can be waiting for a frame that waits for a failed one.
        while finished.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
            settlePaintings(through: unsafe graphiteContext.pollCompletedSubmissionSerial())
        }
        settlePaintings(through: lastPainting)
        while let isCompositionIdle, !isCompositionIdle(50) {}
    }

    /// Waits for the GPU, then hands every client frame back to its
    /// producer: no composition can still sample them. The context releases
    /// after them.
    deinit {
        waitForIdle()
        _ = releaseAllClientResources()
    }
}
#endif
