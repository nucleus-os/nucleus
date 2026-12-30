package import FrameExecution
internal import FramePlanning
package import NucleusGraphics
internal import NucleusRendering
package import RenderModel
import Tracy

extension RenderCore {
    /// Bring the compiled scene, and the images it draws, up to `snapshot`
    /// before any frame of it is drafted.
    func synchronize(with snapshot: RenderSnapshot, through driver: FrameDriver) {
        let start = ContinuousClock.now
        let updated = scene.update(snapshot, paints: resourceHost.paintContents)
        compilation.nanoseconds &+= UInt64(start.duration(to: .now) / .nanoseconds(1))
        compilation.layers &+= UInt64(updated)
        compilation.paintLookups &+= UInt64(scene.paintLookups)
        if Trace.enabled { Trace.plot("swift.renderer.scene.compiled", UInt64(updated)) }
        driver.updateImages(of: scene)
    }

    /// Claim `outputID`'s next frame of the adopted `publication`, for `due`
    /// or as an attempt of its own; see `FrameAdmission.claim`. `cursor` is
    /// the pointer its output pass draws over the scene. A claim the output
    /// still had comes to nothing.
    func claimFrame(
        outputID: UInt64, for due: FrameAdmission.DueFrame? = nil,
        adopted publication: ScenePublication, isWhole: Bool = false, scansOut: Bool = false,
        cursor: CursorComposition = .init()
    ) -> FrameClaim? {
        releaseClaim(outputID: outputID)
        let driver = frameDriver
        return admission.claim(
            outputID: outputID, due, of: publication, isWhole: isWhole, holding: driver
        ) {
            if let driver {
                for handle in resourceHost.runtimeEffects.takeEvictedHandles() {
                    driver.compiledEffects.remove(handle)
                }
                releaseRetiredSnapshots()
                synchronize(with: publication.scene, through: driver)
            }
            return FrameAdmission.ClaimFacts(
                scene: scene.view, resourceHost: resourceHost,
                nextContentGeneration: nextContentGeneration,
                // A key path into a type generic over the GPU would be made
                // anew at run time for every frame, copies or none.
                copies: (pendingFrameCopies[outputID] ?? [])
                    .filter { $0.request.lockGeneration <= publication.scene.lockGeneration }
                    .map { $0.id },
                cursor: cursor, scansOut: scansOut, drawnApart: drawnApart)
        }
    }

    /// Finish `draft` with the content the renderer holds; see
    /// `FrameAdmission.finish`.
    ///
    /// Nil also where a client it draws has newer content than its scene
    /// knew: with less than all of that content's damage, the frame would mix
    /// the two. Its output then claims another. The content source keeps
    /// newer content back meanwhile, so only another reader of the same
    /// client brings this about. And nil where a picture was decoded since
    /// that may only be drawn into a texture, for which the draft has no use.
    func finishFrame(
        _ draft: FrameDraft, of claim: FrameClaim,
        displayConverts: (ContentRange) -> Bool = { _ in false },
        targetHolds: (ContentRange) -> Bool = { _ in false }
    ) -> PreparedFrame? {
        guard let driver = frameDriver, admission.holds(claim), draft.drawnApart == drawnApart
        else { return nil }
        let drawn = draft.plan.resourceSummary.clientSurfaceIDs
        func content(_ client: UInt64) -> UInt64? {
            pendingClientUploads[client]?.generation ?? clients.revision(of: client)
        }
        guard drawn.allSatisfy({ (content($0) ?? 0) < claim.nextContentGeneration })
        else { return nil }
        // The clients' content comes in only now that the frame named it, and
        // before anything is decided from its colors.
        clientContentSource?.provideClientContent(drawn, forOutput: claim.outputID)
        // A client that has none may have gone since.
        guard
            claim.request.snapshot.revision == admission.adoptedRevision
                || drawn.allSatisfy({ content($0) != nil })
        else { return nil }
        return admission.finish(
            draft, of: claim, holding: driver, displayConverts: displayConverts,
            targetHolds: targetHolds)
    }

    /// Prepare `outputID`'s next frame of the adopted `publication` at once,
    /// on the renderer's thread. See `claimFrame` and `finishFrame`.
    package func prepareFrame(
        outputID: UInt64, adopted publication: ScenePublication, isWhole: Bool = false,
        cursor: CursorComposition = .init(),
        displayConverts: (ContentRange) -> Bool = { _ in false }
    ) -> PreparedFrame? {
        guard
            let claim = claimFrame(
                outputID: outputID, adopted: publication, isWhole: isWhole, cursor: cursor)
        else { return nil }
        return finishFrame(claim.draft(), of: claim, displayConverts: displayConverts)
    }

    /// Whether an output's frame is being prepared.
    package var preparesFrame: Bool { admission.preparesFrame }

    /// Whether `outputID`'s frame is being prepared.
    package func preparesFrame(outputID: UInt64) -> Bool {
        admission.preparesFrame(outputID: outputID)
    }

    /// Whether an output's frame is being prepared or decided on.
    package var awaitsFrame: Bool { admission.awaitsFrame }

    /// The claimed frame of `outputID` comes to nothing, if it has one; see
    /// `FrameAdmission.release`.
    func releaseClaim(outputID: UInt64) { evict(admission.release(outputID: outputID)) }

    /// Let go of what is cached to draw `layers`, which the scene dropped.
    func evict(_ layers: Set<UInt64>) {
        guard let kept = composer?.kept else { return }
        for id in layers { kept.releasePaintings(ofLayer: id) }
    }
}
