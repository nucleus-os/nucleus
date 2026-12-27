internal import DmaBufLayout
package import NucleusGraphics
package import NucleusRendering
// The offscreen presenter: puts a `CompositorRenderer`'s frames on virtual
// outputs. Each output is one GBM buffer on the renderer's node, imported as a
// Vulkan render target; the core composites into it exactly as it composites
// into a KMS scanout slot, and a capture reads it back. A frame is presented
// once the GPU completes it; the caller decides when that counts as the
// output's presentation.
//
// LIFETIME: each target's buffer retains the GBM device and its image the
// Vulkan device. Releasing the presenter waits for the GPU, then releases them.

package import FrameExecution
package import FramePlanning
import Glibc
import CompositorDrmC
package import RenderModel
internal import Renderer
package import RendererVulkan
internal import Vulkan
internal import VulkanC

@safe package final class OffscreenPresenter: PresentationBackend {

    package var defersGpuResourceRetirement: Bool { true }
    /// The render device whose frames this presenter composites.
    package let renderer: CompositorRenderer
    var core: RenderCore<VulkanRenderGPU> { renderer.core }
    private let gbm: GbmDeviceLifetime
    private var targets: [UInt64: ScanoutBuffer] = [:]
    private var forced: Set<UInt64> = []
    /// The cursor the frame being made draws.
    private var requestedCursor: OutputCursor?
    /// Whether the frame shows an animated scene at its own time.
    private var samplesScene = false
    /// What that frame drew of each client, once it presented.
    private var contributions: [FrameContribution] = []
    private var displayedCursors: [UInt64: OutputCursor] = [:]

    private init(renderer: CompositorRenderer, gbm: GbmDeviceLifetime) {
        self.renderer = renderer
        self.gbm = gbm
    }

    /// Frames in flight still render into the targets.
    deinit {
        core.waitForGpuIdle()
        for outputID in targets.keys { core.detachOutputGeometry(outputID: outputID) }
    }

    /// Bring up offscreen presentation over `renderer`. Returns nil when GBM
    /// is unavailable on its node.
    package static func create(renderer: CompositorRenderer) -> OffscreenPresenter? {
        guard let gbm = GbmDeviceLifetime(drm: renderer.device) else {
            rendererDrmLog.error("gbm_create_device failed errno=\(rendererErrno())")
            return nil
        }
        let presenter = OffscreenPresenter(renderer: renderer, gbm: gbm)
        renderer.presenter = presenter
        return presenter
    }

    // MARK: Outputs

    /// Give `outputID` a render target of its pixel size and place it.
    /// Returns false when no buffer layout the renderer draws into allocates.
    package func attach(
        outputID: UInt64, pixelWidth: UInt32, pixelHeight: UInt32,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double, color: OutputColorState
    ) -> Bool {
        guard
            let install = prepareAttachment(
                outputID: outputID, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                logicalX: logicalX, logicalY: logicalY, logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                fractionalScale: fractionalScale, color: color)
        else { return false }
        install()
        return true
    }

    /// Keep allocation failure on the reversible side of a multi-head change.
    package func prepareAttachment(
        outputID: UInt64, pixelWidth: UInt32, pixelHeight: UInt32,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double, color: OutputColorState
    ) -> (() -> Void)? {
        let format = drmFormatXRGB8888
        let modifiers = core.gpu.renderTargetDmaBufFormats.filter { $0.format == format }
            .map(\.modifier)
        guard
            let buffer = ScanoutBuffer.allocate(
                gbm: gbm, drmFormat: format, width: pixelWidth,
                height: pixelHeight, modifiers: modifiers, usage: .renderableOnly,
                device: core.gpu.device)
        else {
            rendererDrmLog.error("virtual output \(outputID): render target allocation failed")
            return nil
        }
        return { [self] in
            detach(outputID)
            targets[outputID] = buffer
            core.attachOutputGeometry(
                outputID: outputID,
                logicalX: logicalX, logicalY: logicalY,
                logicalWidth: logicalWidth, logicalHeight: logicalHeight,
                pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                fractionalScale: fractionalScale)
            core.setOutputColor(
                outputID: outputID, color: color, targetBits: drmBitsPerComponent(format))
        }
    }

    /// Move or rescale `outputID` without reallocating its target.
    package func reconfigure(
        outputID: UInt64,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double, color: OutputColorState
    ) -> Bool {
        guard let target = targets[outputID] else { return false }
        core.setOutputColor(
            outputID: outputID, color: color,
            targetBits: drmBitsPerComponent(target.drmFormat))
        core.updateOutputGeometry(
            outputID: outputID,
            logicalX: logicalX, logicalY: logicalY,
            logicalWidth: logicalWidth, logicalHeight: logicalHeight,
            fractionalScale: fractionalScale)
        return true
    }

    /// Release `outputID`'s target once the GPU is done with it.
    package func detach(_ outputID: UInt64) {
        guard targets[outputID] != nil else { return }
        core.waitForGpuIdle()
        core.detachOutputGeometry(outputID: outputID)
        targets[outputID] = nil
        displayedCursors[outputID] = nil
        forced.remove(outputID)
    }

    // MARK: Frames

    /// Compose `id`'s next frame of the scene the renderer adopted, with
    /// `cursor` drawn over it, as it is at `targetNs`. Only a submitted frame
    /// has contributions.
    package func renderOutput(
        _ id: UInt64, adopted publication: ScenePublication, targetNs: UInt64,
        cursor: OutputCursor?
    ) -> (report: OutputFrameReport, contributions: [FrameContribution]) {
        releaseCompletedWork()
        requestedCursor = cursor
        defer {
            requestedCursor = nil
            contributions = []
        }
        var report: OutputFrameReport?
        let shown = publication.sampled(at: targetNs)
        samplesScene = shown != nil
        core.renderReady(backend: self, outputs: [id], adopted: shown ?? publication) {
            report = $0
        }
        guard let report else { preconditionFailure("each output asked for has a report") }
        renderer.recoverIfLost()
        return (report, contributions)
    }

    /// The highest submission serial the GPU has completed, releasing what
    /// the completed frames held.
    @discardableResult
    package func releaseCompletedWork() -> UInt64 {
        let completed = core.pollCompletedSubmissionSerial()
        core.releaseRetiredGpuResources(completedSubmissionSerial: completed)
        return completed
    }

    // MARK: PresentationBackend

    package func presentableOutputIDs() -> [UInt64] {
        targets.keys.sorted()
    }

    package func isReadyToPresent(_ outputID: UInt64) -> Bool {
        targets[outputID] != nil
    }

    /// Like a DRM output, the ring's format is the output's, not the content's.
    package func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}

    package func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        guard let target = targets[outputID] else { return nil }
        return VulkanFrameTarget(
            image: target.imageHandle,
            width: Int32(target.width),
            height: Int32(target.height),
            format: vulkanFormatForDrm(target.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: core.gpu.device.graphicsQueueFamily,
            hasAlpha: false,
            kind: .offscreen)
    }

    package func present(_ frame: RecordedFrame) -> PresentationAnswer {
        let outputID = frame.outputID
        guard targets[outputID] != nil else { return .refused }
        forced.remove(outputID)
        displayedCursors[outputID] = requestedCursor
        contributions = frame.contributions
        _ = renderer.takeClientAcquires(for: frame.acquiredClientSurfaceIDs)
        return .accepted
    }

    package func wantsPresent(_ outputID: UInt64) -> Bool {
        forced.contains(outputID) || requestedCursor != displayedCursors[outputID]
    }

    package func samplesAnimation(_ outputID: UInt64) -> Bool { samplesScene }

    package func cursorComposition(_ outputID: UInt64) -> CursorComposition {
        CursorComposition(previous: displayedCursors[outputID], image: requestedCursor)
    }

    package func didPresentFrame() {}

    /// Present `outputID` on the next frame even with nothing new to draw, as
    /// a display does for a cursor on its own plane.
    package func forcePresent(outputID: UInt64) {
        if targets[outputID] != nil { forced.insert(outputID) }
    }
}

extension OffscreenPresenter: RendererPresenter {
    func clientBufferImported(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFence: SyncFile
    ) {}

    func clientBufferReleased(_ clientSurfaceID: UInt64) {}

    func clientBufferDestroyed(_ identity: AnyObject) {}

    /// Each target is imported into the replacement device and drawn in full.
    func deviceReplaced() -> Bool {
        let device = core.gpu.device
        for (outputID, target) in targets where !target.reimport(on: device) {
            rendererDrmLog.error(
                "virtual output \(outputID): its target could not be imported anew")
            return false
        }
        forced.formUnion(targets.keys)
        return true
    }
}

/// Virtual outputs draw on one renderer, where their backend runs, so a
/// request runs at once, and one that finds the device lost has it replaced
/// before returning.
extension OffscreenPresenter: RendererRequestQueue {
    package var renderDevices: [Int: RenderDeviceIdentity] {
        [primaryRenderPlace: renderer.identity]
    }

    package func renderer(drawing outputID: UInt64) -> Int? {
        targets[outputID] == nil ? nil : primaryRenderPlace
    }

    @discardableResult
    package func post(to place: Int, _ request: @escaping @Sendable (CompositorRenderer) -> Void)
        -> Bool
    {
        precondition(place == primaryRenderPlace, "virtual outputs draw on one renderer")
        request(renderer)
        renderer.recoverIfLost()
        return true
    }
}
