// Layer copies: a subtree of a context's layers drawn offscreen, as a
// published scene holds it, and copied into a frame copy's destination in a
// submission of its own. A window captured on its own is one: its layers draw
// at its output's scale whether or not any output shows them.

internal import FramePlanning
package import RenderModel
import SkiaGraphiteBridge

/// A copy of the layers under one root of a published scene.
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

extension RenderCore {
    /// Draw `request`'s layers as the adopted `publication` holds them and
    /// copy them into its destination, without waiting for a frame.
    /// `completion` gets the outcome, never from this call. Returns whether
    /// the copy is under way, which one that is refused or could not be drawn
    /// is not; see `requestFrameCopy` for `id`.
    package func copyLayers(
        _ id: UInt64, _ request: LayerCopyRequest<GPU.FrameTarget>,
        adopted publication: ScenePublication,
        completion: @escaping (FrameCopyOutcome) -> Void
    ) -> Bool {
        guard lockComposition == nil, !isStalled, let driver = frameDriver,
            outputTargets[request.outputID] != nil, request.width > 0, request.height > 0,
            request.logicalWidth > 0, request.logicalHeight > 0
        else {
            rejectCapture()
            return false
        }
        // A copy that fails before its submission is refused instead.
        let submission = LayerCopySubmission()
        let copy = PendingFrameCopy(
            id: id,
            request: FrameCopyRequest(
                outputID: request.outputID, width: request.width, height: request.height,
                destination: request.destination),
            completion: { outcome in if submission.submitted { completion(outcome) } })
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
        driver.synchronize(with: publication.scene)
        let draft = FrameDraft(
            FrameDriver.FramePlanRequest(
                snapshot: publication.scene, target: target,
                frame: FrameInfo(
                    outputId: request.outputID, width: target.pixelSize.width,
                    height: target.pixelSize.height, scale: target.scale, frameSerial: serial,
                    fullDamage: true),
                roots: ([ContextID(raw: request.contextID)], [request.rootLayerID])),
            scene: driver.scene.view, content: resourceHost)
        // The layers draw the client content committed so far, whether or not
        // an output frame has drawn it yet.
        let clients = draft.plan.resourceSummary.clientSurfaceIDs
        clientContentSource?.provideClientContent(clients, forOutput: nil)
        guard submitPendingClientUploads(for: clients) else { return false }
        finishPipelineWarmup()
        guard
            let drawn = unsafe driver.renderOffscreen(
                draft,
                resolver: RenderCoreFrameResourceResolver(
                    owner: self, lease: publication.scene.lease))
        else { return false }
        let recorded = unsafe drawFrameCopies(
            [copy], from: drawn.image, showing: nil, driver: driver)
        guard !recorded.isEmpty else {
            // The drawing samples client surfaces under acquires only this
            // submission would have waited on, so no later recording may
            // carry it.
            driver.discardRecording()
            return false
        }
        let submitted = unsafe driver.submitRecording { recording in
            unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: drawn.acquiredSurfaceIDs,
                submissionSerial: serial)
        }
        guard let submitted, acceptGraphiteSubmission(submitted) else { return false }
        lastSubmittedSerial = serial
        showFrameCopies(trackFrameCopies(recorded, serial: serial))
        submission.submitted = true
        return inFlightFrameCopies[id] != nil
    }
}

/// Whether a layer copy is under way, before which its outcome is dropped.
private final class LayerCopySubmission {
    var submitted = false
}
