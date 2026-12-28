// Layer copies: a subtree of a context's layers drawn offscreen, as a
// published scene holds it, and copied into a frame copy's destination in a
// submission of its own. A window captured on its own is one: its layers draw
// at its output's scale whether or not any output shows them.

internal import FrameExecution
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
    /// The point of the layers' world at the copy's top left.
    package var logicalX: Double
    package var logicalY: Double
    /// The output's scale: the copy's pixels to a point.
    package var scale: Double
    /// The copy's size in pixels.
    package var width: Int32
    package var height: Int32
    package var destination: FrameCopyDestination<Target>

    package init(
        contextID: UInt32, rootLayerID: UInt64, outputID: UInt64, logicalX: Double,
        logicalY: Double, scale: Double, width: Int32, height: Int32,
        destination: FrameCopyDestination<Target>
    ) {
        self.contextID = contextID
        self.rootLayerID = rootLayerID
        self.outputID = outputID
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.scale = scale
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
        guard admission.lockComposition == nil, !isStalled, let driver = frameDriver,
            admission.target(outputID: request.outputID) != nil, request.width > 0,
            request.height > 0, request.scale > 0, takesFrameCopies, hasQueueRoom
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
            report: FrameCopyReport { outcome in
                if submission.submitted { completion(outcome) }
            })
        var target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: request.outputID,
                logicalRect: LogicalRect(
                    x: request.logicalX, y: request.logicalY,
                    width: Double(request.width) / request.scale,
                    height: Double(request.height) / request.scale),
                pixelSize: PixelSize(
                    width: UInt32(request.width), height: UInt32(request.height)),
                fractionalScale: request.scale))
        target.headroom = admission.headroom(outputID: request.outputID)
        synchronize(with: publication.scene, through: driver)
        let draft = FrameDraft(
            FramePlanRequest(
                snapshot: publication.scene, target: target,
                frame: FrameInfo(
                    outputId: request.outputID, width: target.pixelSize.width,
                    height: target.pixelSize.height, scale: target.scale, fullDamage: true),
                roots: ([ContextID(raw: request.contextID)], [request.rootLayerID]),
                drawsTextInPlace: drawsTextInPlace),
            scene: scene.view, content: resourceHost)
        // The layers draw the client content committed so far, whether or not
        // an output frame has drawn it yet.
        let clients = draft.plan.resourceSummary.clientSurfaceIDs
        clientContentSource?.provideClientContent(clients, forOutput: nil)
        guard submitPendingClientUploads(for: clients) else { return false }
        finishPipelineWarmup()
        guard
            let ready = readyFrameCopy(
                copy, from: draft.repair.composition.output, showing: nil, driver: driver)
        else { return false }
        let lease = publication.scene.lease
        let submitted =
            if let composer {
                compose(
                    [ready].compactMap(\.composed), of: .layers(draft), holding: lease,
                    with: composer)
            } else {
                draw(
                    [ready].compactMap(\.graphite), of: draft, holding: lease, with: driver)
            }
        guard let submitted else { return false }
        showFrameCopies(
            trackFrameCopies([ready], drawn: submitted.drawn, serial: submitted.serial))
        // One that could not be given to its reader has already failed.
        guard ready.report.isAwaited else { return false }
        submission.submitted = true
        return true
    }

    /// Have Graphite draw `draft`'s layers, whose pictures `lease` holds, and
    /// `copies` of them. Nil when nothing was submitted, as when any of the
    /// copies could not be drawn.
    private func draw(
        _ copies: [FrameCopyTarget], of draft: FrameDraft, holding lease: SnapshotLease?,
        with driver: FrameDriver
    ) -> (drawn: DrawnCopies, serial: UInt64)? {
        guard
            let drawn = driver.drawOffscreen(
                draft, resolver: RenderCoreFrameResourceResolver(owner: self, lease: lease),
                copies: copies), drawn.failedCopies.isEmpty
        else {
            // The drawing samples client surfaces under acquires only this
            // submission would have waited on, so no later recording may
            // carry it.
            driver.discardRecording()
            return nil
        }
        let submitted = unsafe submitRecording(of: driver) { recording, serial in
            unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: drawn.acquiredSurfaceIDs,
                submissionSerial: serial)
        }
        return submitted.map { (DrawnCopies(), $0) }
    }
}

/// Whether a layer copy is under way, before which its outcome is dropped.
private final class LayerCopySubmission {
    var submitted = false
}
