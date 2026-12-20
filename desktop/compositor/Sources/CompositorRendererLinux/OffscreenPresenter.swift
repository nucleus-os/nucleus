package import DmaBufLayout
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

package import FramePlanning
import Glibc
import CompositorDrmC
internal import RenderModel
package import Renderer
package import RendererVulkan
internal import Vulkan
internal import VulkanC

@MainActor
@safe package final class OffscreenPresenter: PresentationBackend {

    package var defersGpuResourceRetirement: Bool { true }
    /// The render device whose frames this presenter composites.
    package let renderer: CompositorRenderer
    var core: RenderCore<VulkanRenderGPU> { renderer.core }
    private let gbm: GbmDeviceLifetime
    private var targets: [UInt64: ScanoutBuffer] = [:]
    private var forced: Set<UInt64> = []
    private var desiredCursors: [UInt64: OutputCursor] = [:]
    private var displayedCursors: [UInt64: OutputCursor] = [:]

    private init(renderer: CompositorRenderer, gbm: GbmDeviceLifetime) {
        self.renderer = renderer
        self.gbm = gbm
    }

    /// Frames in flight still render into the targets.
    isolated deinit {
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
    ) -> (@MainActor () -> Void)? {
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
        desiredCursors[outputID] = nil
        displayedCursors[outputID] = nil
        forced.remove(outputID)
    }

    // MARK: Frames

    /// Compose `id`'s next frame of the scene the renderer adopted, or of the
    /// scene as it is now.
    package func renderOutput(
        _ id: UInt64, adopted publication: ScenePublication? = nil
    ) -> (outcome: OutputRenderOutcome, contributions: [FrameContribution]) {
        releaseCompletedWork()
        var outcome = OutputRenderOutcome.failed(.unavailable)
        core.renderReady(backend: self, outputs: [id], adopted: publication) { _, result in
            outcome = result
        }
        return (outcome, outcome == .submitted ? core.lastFrameContributions : [])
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

    package func present(_ outputID: UInt64) -> Bool {
        guard targets[outputID] != nil else { return false }
        forced.remove(outputID)
        displayedCursors[outputID] = desiredCursors[outputID]
        _ = renderer.takeAcquireFenceDiagnostics(for: core.lastFrameAcquiredSurfaceIDs)
        return true
    }

    package func wantsPresent(_ outputID: UInt64) -> Bool {
        forced.contains(outputID) || desiredCursors[outputID] != displayedCursors[outputID]
    }

    package func setComposedCursor(_ image: OutputCursor?, on outputID: UInt64) {
        desiredCursors[outputID] = image
    }

    package func cursorComposition(_ outputID: UInt64) -> CursorComposition {
        CursorComposition(previous: displayedCursors[outputID], image: desiredCursors[outputID])
    }

    package func didPresentFrame() {}
    package func pauseSession() {}
    package func resumeSession() {}

}

extension OffscreenPresenter: RendererPresenter {
    package var presentationClockID: UInt32 { UInt32(CLOCK_MONOTONIC) }

    /// A virtual output has no planes to scan a client buffer out on.
    package func scanoutFormats(
        outputID: UInt64
    ) -> (device: UInt64, formats: [DmaBufFormatModifier])? { nil }

    package func gammaRampSize(outputID: UInt64) -> UInt32 {
        targets[outputID] == nil ? 0 : UInt32(OutputGammaRamp.size)
    }

    package func applyGamma(
        outputID: UInt64, red: [UInt16], green: [UInt16], blue: [UInt16]
    ) -> Bool {
        guard targets[outputID] != nil else { return false }
        return core.applyGammaRamp(outputID: outputID, red: red, green: green, blue: blue)
    }

    package func clearGamma(outputID: UInt64) {
        core.setOutputGammaRamp(outputID: outputID, nil)
    }

    package func forcePresent(outputID: UInt64) {
        if targets[outputID] != nil { forced.insert(outputID) }
    }

    package func clientBufferImported(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFenceFD: Int32
    ) {
        if acquireFenceFD >= 0 { close(acquireFenceFD) }
    }

    package func clientBufferReleased(_ clientSurfaceID: UInt64) {}
}
