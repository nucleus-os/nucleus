// The offscreen presenter: puts a `CompositorRenderer`'s frames on virtual
// outputs. Each output is one GBM buffer on the renderer's node, imported as a
// Vulkan render target; the core composites into it exactly as it composites
// into a KMS scanout slot, and a capture reads it back. A frame is presented
// once the GPU completes it; the caller decides when that counts as the
// output's presentation.
//
// LIFETIME: the targets are released before the renderer's device, in
// `shutdown()`, which leaves the renderer ready to tear down.

import Glibc
import NucleusCompositorDrmC
internal import NucleusRenderModel
package import NucleusRenderer
package import NucleusRendererVulkan
internal import Vulkan
internal import VulkanC

@MainActor
@safe package final class OffscreenPresenter: PresentationBackend {
    package typealias GPU = VulkanRenderGPU

    /// One frame the core submitted into an output's target.
    package struct Submission: Sendable, Equatable {
        package var outputID: UInt64
        /// The render core's submission serial; the frame is complete once
        /// `completedSerial()` reaches it.
        package var serial: UInt64
        /// The client surfaces the frame sampled.
        package var sampledIOSurfaceIDs: [UInt64]
    }

    private struct Target {
        let slot: ScanoutSlot
        let width: UInt32
        let height: UInt32
        let format: UInt32
    }

    package var defersGpuResourceRetirement: Bool { true }
    /// The render device whose frames this presenter composites.
    package let renderer: CompositorRenderer
    var core: RenderCore<VulkanRenderGPU> { renderer.core }
    private var gbmBox: GbmDevice?
    private let gbmHandle: OpaquePointer
    private var targets: [UInt64: Target] = [:]
    private var scheduled: Set<UInt64>?
    private var forced: Set<UInt64> = []
    private var submissions: [Submission] = []

    private init(renderer: CompositorRenderer, gbm: consuming GbmDevice, gbmHandle: OpaquePointer) {
        self.renderer = renderer
        unsafe self.gbmHandle = gbmHandle
        self.gbmBox = consume gbm
    }

    /// Bring up offscreen presentation over `renderer`. Returns nil when GBM
    /// is unavailable on its node.
    package static func create(renderer: CompositorRenderer) -> OffscreenPresenter? {
        guard
            let gbm = GbmDevice(borrowingFd: renderer.device.fileDescriptor),
            let gbmHandle = unsafe gbm.handle
        else {
            logRendererDrm("gbm_create_device failed errno=\(rendererErrno())")
            return nil
        }
        let presenter = unsafe OffscreenPresenter(
            renderer: renderer, gbm: consume gbm, gbmHandle: gbmHandle)
        renderer.presenter = presenter
        return presenter
    }

    // MARK: Outputs

    /// Give `outputID` a render target of its pixel size and place it.
    /// Returns false when no buffer layout the renderer draws into allocates.
    package func attach(
        outputID: UInt64, pixelWidth: UInt32, pixelHeight: UInt32,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double
    ) -> Bool {
        detach(outputID)
        let format = drmFormatXRGB8888
        let modifiers = core.gpu.renderTargetDmaBufFormats.filter { $0.format == format }
            .map(\.modifier)
        guard
            let buffer = unsafe DRMScanoutBufferAllocation.allocate(
                gbmDevice: gbmHandle, drmFormat: format, width: pixelWidth,
                height: pixelHeight, modifiers: modifiers, usage: .renderableOnly,
                device: core.gpu.deviceHandle, dispatch: core.gpu.deviceDispatch)
        else {
            logRendererDrm("virtual output \(outputID): render target allocation failed")
            return false
        }
        let imageHandle = unsafe buffer.image.handle
        let modifier = unsafe buffer.modifier
        let owner = unsafe buffer.makeOwner()
        targets[outputID] = Target(
            slot: unsafe ScanoutSlot(
                imageHandle: imageHandle, fbId: 0, modifier: modifier, owner: consume owner),
            width: pixelWidth, height: pixelHeight, format: format)
        core.attachOutputGeometry(
            outputID: outputID,
            logicalX: logicalX, logicalY: logicalY,
            logicalWidth: logicalWidth, logicalHeight: logicalHeight,
            pixelWidth: pixelWidth, pixelHeight: pixelHeight,
            fractionalScale: fractionalScale)
        return true
    }

    /// Move or rescale `outputID` without reallocating its target.
    package func reconfigure(
        outputID: UInt64,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double
    ) -> Bool {
        guard targets[outputID] != nil else { return false }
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
        forced.remove(outputID)
    }

    // MARK: Frames

    /// Composite `outputIDs` that have something new to show, returning the
    /// frames submitted.
    package func render(outputIDs: Set<UInt64>) -> [Submission] {
        releaseCompletedWork()
        scheduled = outputIDs
        defer { scheduled = nil }
        _ = core.renderReady(backend: self)
        let submitted = submissions
        submissions = []
        return submitted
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
        let ids = scheduled.map { Set(targets.keys).intersection($0) } ?? Set(targets.keys)
        return ids.sorted()
    }

    package func isReadyToPresent(_ outputID: UInt64) -> Bool {
        targets[outputID] != nil
    }

    package func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        guard let target = targets[outputID] else { return nil }
        return unsafe VulkanFrameTarget(
            image: target.slot.imageHandle,
            width: Int32(target.width),
            height: Int32(target.height),
            format: vulkanFormatForDrm(target.format),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: core.gpu.graphicsFamily,
            hasAlpha: false,
            kind: .offscreen)
    }

    package func present(_ outputID: UInt64) -> Bool {
        guard targets[outputID] != nil else { return false }
        forced.remove(outputID)
        submissions.append(
            Submission(
                outputID: outputID, serial: core.lastSubmittedSerial,
                sampledIOSurfaceIDs: core.lastFrameAcquiredSurfaceIDs))
        _ = renderer.takeAcquireFenceDiagnostics(for: core.lastFrameAcquiredSurfaceIDs)
        return true
    }

    package func wantsPresent(_ outputID: UInt64) -> Bool {
        forced.contains(outputID)
    }

    package func didPresentFrame() {}
    package func pauseSession() {}
    package func resumeSession() {}

    // MARK: Teardown

    /// Release every target after the GPU finishes with them. The renderer
    /// can then shut down.
    package func shutdown() {
        core.waitForGpuIdle()
        for outputID in targets.keys { core.detachOutputGeometry(outputID: outputID) }
        targets.removeAll()
        renderer.presenter = nil
        gbmBox = nil
    }
}

extension OffscreenPresenter: RendererPresenter {
    package var presentationClockID: UInt32 { UInt32(CLOCK_MONOTONIC) }

    /// A virtual output has no planes to scan a client buffer out on.
    package func scanoutFormats(
        outputID: UInt64
    ) -> (device: UInt64, formats: [DmaBufFormatModifier])? { nil }

    package func gammaRampSize(outputID: UInt64) -> UInt32 { 0 }

    package func applyGamma(
        outputID: UInt64, red: [UInt16], green: [UInt16], blue: [UInt16]
    ) -> Bool { false }

    package func clearGamma(outputID: UInt64) {}

    package func forcePresent(outputID: UInt64) {
        if targets[outputID] != nil { forced.insert(outputID) }
    }

    package func captureOverlay(outputID: UInt64) -> CaptureOverlay? { nil }

    package func clientBufferImported(_ buffer: ImportedClientBuffer, acquireFenceFD: Int32) {
        if acquireFenceFD >= 0 { close(acquireFenceFD) }
    }

    package func takeOverRelease(
        of iosurfaceID: UInt64, _ release: @escaping @MainActor () -> Void
    ) -> Bool { false }

    package func clientBufferReleased(_ iosurfaceID: UInt64) {}
}
