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

/// The Metal device every Apple renderer records on.
///
/// Main-actor isolation serializes the C++ RAII context value and the client
/// texture tables. `teardown()` releases Graphite before the device.
@MainActor
@safe package final class MetalRenderGPU: RenderGPU {
    package typealias FrameTarget = MetalFrameTarget
    package typealias ClientImage = any MTLTexture

    package let device: any MTLDevice
    /// The queue Graphite submits on; drawable presentation and completion
    /// markers commit here so they order behind Graphite's work.
    package let queue: any MTLCommandQueue
    package private(set) var graphiteContext: nucleus.skia.GraphiteContext

    /// Client textures currently displayed, keyed by IOSurface id. The registry
    /// samples their Graphite wraps; these references keep the textures alive.
    private var clientTextures: [UInt64: any MTLTexture] = [:]
    /// Replaced client textures kept alive until the submission that last
    /// sampled them completes.
    private var retiredClientTextures:
        [(serial: UInt64, releaseID: UInt64, texture: any MTLTexture)] = []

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
        unsafe graphiteContext.reset()
        var replacement = unsafe Self.makeGraphiteContext(device: device, queue: queue)
        guard unsafe replacement.isValid() else {
            unsafe replacement.reset()
            return false
        }
        unsafe graphiteContext = replacement
        return true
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
        let result = unsafe graphiteContext.submitAsync(recording, submissionSerial)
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
        unsafe graphiteContext.submitAsync(recording, submissionSerial)
    }

    // MARK: - Client surfaces

    /// Client textures carry no producer acquire: their producers finish
    /// writing before they commit.
    package func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool {
        false
    }

    package func importClientImage(
        _ image: any MTLTexture,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        let wrapped = unsafe recorder.wrapBackendImage(Self.describe(image, hasAlpha: true))
        guard unsafe wrapped.isValid() else { return nil }
        retireClientImage(forClientSurface: clientSurfaceID, at: previousRetirementSerial)
        clientTextures[clientSurfaceID] = image
        return unsafe wrapped
    }

    package func retireClientImage(
        forClientSurface clientSurfaceID: UInt64,
        at submissionSerial: UInt64
    ) {
        guard let texture = clientTextures.removeValue(forKey: clientSurfaceID) else { return }
        retiredClientTextures.append((submissionSerial, clientSurfaceID, texture))
    }

    package func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64) {
        retireClientImage(forClientSurface: clientSurfaceID, at: submissionSerial)
    }

    package func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64] {
        var releasedIDs: [UInt64] = []
        retiredClientTextures.removeAll { retired in
            guard
                ClientResourceRetirement(submissionSerial: retired.serial)
                    .isComplete(completedSubmissionSerial: completedSerial)
            else { return false }
            releasedIDs.append(retired.releaseID)
            return true
        }
        return releasedIDs
    }

    package func releaseAllClientResources() -> [UInt64] {
        clientTextures.removeAll()
        let releasedIDs = retiredClientTextures.map(\.releaseID)
        retiredClientTextures.removeAll()
        return releasedIDs
    }

    /// Commit an empty command buffer and wait for it: the queue executes in
    /// order, so its completion means every earlier submission completed.
    package func waitForIdle() {
        guard let marker = queue.makeCommandBuffer() else { return }
        marker.commit()
        marker.waitUntilCompleted()
    }

    package func teardown() {
        unsafe graphiteContext.reset()
        clientTextures.removeAll()
        retiredClientTextures.removeAll()
    }
}
#endif
