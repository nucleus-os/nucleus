// Layer copies: a subtree of a context's layers drawn offscreen, as it is
// now, and copied into a frame copy's destination in a submission of its
// own. A window captured on its own is one: its layers draw at its output's
// scale whether or not any output shows them.

internal import FramePlanning
internal import RenderModel
import SkiaGraphiteBridge

/// A copy of the layers under one root, drawn as they are now.
package struct LayerCopyRequest<Target> {
    /// The context and root whose layers the copy draws.
    package var contextID: UInt32
    package var rootLayerID: UInt64
    /// The output whose scale and resources the copy draws with.
    package var outputID: UInt64
    /// The logical rectangle of the layers' world the copy shows.
    package var logicalX: Double
    package var logicalY: Double
    package var logicalWidth: Double
    package var logicalHeight: Double
    /// The copy's size in pixels: the rectangle at the output's scale.
    package var width: Int32
    package var height: Int32
    package var destination: FrameCopyDestination<Target>

    package init(
        contextID: UInt32, rootLayerID: UInt64, outputID: UInt64, logicalX: Double,
        logicalY: Double, logicalWidth: Double, logicalHeight: Double, width: Int32,
        height: Int32, destination: FrameCopyDestination<Target>
    ) {
        self.contextID = contextID
        self.rootLayerID = rootLayerID
        self.outputID = outputID
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.width = width
        self.height = height
        self.destination = destination
    }
}

@MainActor
extension RenderCore {
    /// Draw `request`'s layers as they are now and copy them into its
    /// destination, without waiting for a frame. `onEvent` reports
    /// `.unchanged(frame: 0)` then the outcome; it is never called from this
    /// call. Returns the copy's id for `cancelFrameCopy`, or nil when the copy
    /// is refused or could not be drawn.
    @discardableResult
    package func copyLayers(
        _ request: LayerCopyRequest<GPU.FrameTarget>,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) -> UInt64? {
        guard lockComposition == nil, !captureWorkStalled, let driver = frameDriver,
            outputTargets[request.outputID] != nil, request.width > 0, request.height > 0,
            request.logicalWidth > 0, request.logicalHeight > 0
        else {
            rejectCapture()
            return nil
        }
        guard let publication = publishScene() else {
            rejectCapture()
            return nil
        }
        let id = allocateCaptureRequestID()
        // Events wait for the submission: a copy that fails before it is
        // refused instead.
        let submission = LayerCopySubmission()
        let copy = PendingFrameCopy(
            id: id,
            request: FrameCopyRequest(
                outputID: request.outputID, width: request.width, height: request.height,
                destination: request.destination),
            onEvent: { event in if submission.submitted { onEvent(event) } })
        var target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: request.outputID,
                logicalRect: LogicalRect(
                    x: request.logicalX, y: request.logicalY, width: request.logicalWidth,
                    height: request.logicalHeight),
                pixelSize: PixelSize(
                    width: UInt32(request.width), height: UInt32(request.height)),
                fractionalScale: Double(request.width) / request.logicalWidth))
        target.headroom = outputHeadroom(request.outputID)
        let serial = allocateSubmissionSerial()
        driver.scene.update(publication.scene, paints: resourceHost.paintContents)
        let plan = driver.scene.buildFramePlan(
            target: target,
            frame: FrameInfo(
                outputId: request.outputID, width: target.pixelSize.width,
                height: target.pixelSize.height, scale: target.scale, frameSerial: serial,
                fullDamage: true),
            rootContexts: [ContextID(raw: request.contextID)],
            rootLayerIDs: [request.rootLayerID])
        // The layers draw the client content committed so far, whether or not
        // an output frame has drawn it yet.
        submitPendingClientUploads()
        finishPipelineWarmup()
        guard
            let drawn = unsafe driver.renderOffscreen(
                plan, target: target,
                resolver: RenderCoreFrameResourceResolver(
                    owner: self, lease: publication.scene.lease))
        else { return nil }
        let recorded = unsafe drawFrameCopies([copy], from: drawn.image, driver: driver)
        guard !recorded.isEmpty else {
            // The drawing samples client surfaces under acquires only this
            // submission would have waited on, so no later recording may
            // carry it.
            driver.discardRecording()
            return nil
        }
        let submitted = unsafe driver.submitRecording { recording in
            unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: drawn.acquiredSurfaceIDs,
                submissionSerial: serial)
        }
        guard let submitted, acceptGraphiteSubmission(submitted) else { return nil }
        lastSubmittedSerial = serial
        submission.submitted = true
        for copy in recorded { copy.onEvent(.unchanged(frame: 0)) }
        submittedFrameCopies(recorded, serial: serial)
        return id
    }
}

/// Whether a layer copy's submission was accepted, before which its events
/// are dropped.
@MainActor
private final class LayerCopySubmission {
    var submitted = false
}
