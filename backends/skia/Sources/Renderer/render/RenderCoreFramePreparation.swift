internal import FramePlanning
package import NucleusGraphics
internal import NucleusRendering
package import RenderModel

/// One output's next frame while it is prepared: everything its preparation
/// reads, and the output's hold on the frame. `draft` asks nothing of the
/// renderer, so it runs on any thread while the renderer goes on.
///
/// The frame has taken its output's damage. What changes from then on is
/// damage for the frame after it, so a newer scene, another output or a
/// slower thread never cancels it.
package struct FrameClaim: Sendable {
    let id: UInt64
    let request: FrameDriver.FramePlanRequest
    let scene: CompiledView
    let resourceHost: SwiftResourceHost
    let topology: OutputTopology
    let device: UInt64
    let resourceGeneration: UInt64
    /// The first content generation given out after the claim.
    let nextContentGeneration: UInt64
    /// Whether the output owes a frame that changes nothing it shows.
    let isForced: Bool
    /// Whether the display may show a client's buffer under the frame.
    let scansOut: Bool
    /// The copies that asked for a frame before the claim.
    let copies: [UInt64]

    package var outputID: UInt64 { request.target.outputId }

    /// Prepare the frame as far as it goes without its renderer.
    package func draft() -> FrameDraft {
        FrameDraft(request, scene: scene, content: resourceHost)
    }
}

/// What starting an output's frame came to.
package enum FrameStart {
    /// The output takes no frame now, shows nothing new or shows a client's
    /// buffer.
    case reported(OutputFrameReport)
    /// The frame has yet to be prepared and completed.
    case claimed(FrameClaim)
}

/// What the renderer keeps of a claim until its frame goes to its display or
/// comes to nothing.
struct HeldClaim {
    let id: UInt64
    let binding: OutputPresentationLedger.Binding?
    /// Whether the output had to show a frame, which a claim that comes to
    /// nothing leaves owed.
    let neededInitialFrame: Bool
    /// The attempt the claim is for, until it ends or its frame is offered;
    /// nil while nothing records.
    var attempt: FrameAttempt?
    /// The layers, and the shadows of layers, that later scenes dropped. The
    /// frame can still draw them, and what it cached for them goes after it.
    var droppedLayers: Set<UInt64> = []
    var droppedShadows: Set<UInt64> = []
}

extension RenderCore {
    /// Claim `outputID`'s next frame of the adopted `publication`, before any
    /// target exists. `cursor` is the pointer its output pass draws over the
    /// scene. A claim the output still had comes to nothing. Nil where the
    /// output takes no frame now, which leaves `attempt` to its caller.
    func claimFrame(
        outputID: UInt64, adopted publication: ScenePublication, forceFullDamage: Bool = false,
        isForced: Bool = false, scansOut: Bool = false, cursor: CursorComposition = .init(),
        attempt: FrameAttempt? = nil
    ) -> FrameClaim? {
        releaseClaim(outputID: outputID)
        let scene = publication.scene
        guard let driver = frameDriver, let topology = outputTopology(outputID),
            let pending = outputPresentationLedger.entries[outputID],
            offeredFrames[outputID] == nil
        else { return nil }
        for handle in resourceHost.runtimeEffects.takeEvictedHandles() {
            driver.evictCompiledEffect(handle)
        }
        releaseRetiredSnapshots()
        driver.synchronize(with: scene)
        let resourceGeneration = driver.imageResourceRevision(outputID: outputID)
        let owed = outputsNeedingInitialFrame.remove(outputID) != nil
        let target = topology.target
        let request = FrameDriver.FramePlanRequest(
            snapshot: scene, damage: pending.damage, target: target,
            frame: FrameInfo(
                outputId: outputID, width: target.pixelSize.width,
                height: target.pixelSize.height, scale: target.scale,
                fullDamage: forceFullDamage || pending.fullRepair || owed),
            publicationNs: publication.elapsedNs,
            history: driver.compositionHistory(output: outputID), cursor: cursor)
        outputPresentationLedger.offer(
            pending.binding, treeRevision: scene.revision, lockGeneration: scene.lockGeneration,
            resourceGeneration: resourceGeneration)
        claimSequence &+= 1
        frameClaims[outputID] = HeldClaim(
            id: claimSequence, binding: pending.binding, neededInitialFrame: owed,
            attempt: attempt)
        return FrameClaim(
            id: claimSequence, request: request, scene: driver.scene.view,
            resourceHost: resourceHost, topology: topology, device: deviceGeneration,
            resourceGeneration: resourceGeneration, nextContentGeneration: nextContentGeneration,
            isForced: isForced || owed,
            scansOut: scansOut && scene.lockComposition == nil,
            copies: (pendingFrameCopies[outputID] ?? [])
                .filter { $0.request.lockGeneration <= scene.lockGeneration }.map(\.id))
    }

    /// Finish `draft` with the content the renderer holds. `displayConverts`
    /// says whether the display converts a composition of the colors it is
    /// given, in place of the output's final pass. `targetHolds` says whether
    /// a frame of those colors can be drawn into the display's image itself.
    ///
    /// Nil once the claim came to nothing or what the frame may show moved
    /// on, and also where a client it draws has newer content than its scene
    /// knew: with less than all of that content's damage, the frame would mix
    /// the two. Its output then claims another. The content source keeps
    /// newer content back meanwhile, so only another reader of the same
    /// client brings this about.
    func finishFrame(
        _ draft: FrameDraft, of claim: FrameClaim,
        displayConverts: (ContentRange) -> Bool = { _ in false },
        targetHolds: (ContentRange) -> Bool = { _ in false }
    ) -> PreparedFrame? {
        let outputID = claim.outputID
        guard let driver = frameDriver, frameClaims[outputID]?.id == claim.id else { return nil }
        let scene = claim.request.snapshot
        let clients = draft.plan.resourceSummary.clientSurfaceIDs
        func content(_ client: UInt64) -> UInt64? {
            pendingClientUploads[client]?.generation
                ?? driver.registry.contentRevision(.clientSurface(client))
        }
        guard clients.allSatisfy({ (content($0) ?? 0) < claim.nextContentGeneration })
        else { return nil }
        // The clients' content comes in only now that the frame named it, and
        // before anything is decided from its colors.
        clientContentSource?.provideClientContent(clients, forOutput: outputID)
        // A client that has none may have gone since.
        guard scene.revision == adoptedRevision || clients.allSatisfy({ content($0) != nil })
        else { return nil }
        let contentRange = driver.contentRange(of: draft)
        let prepared = draft.prepared(
            with: FrameDraft.Facts(
                generations: FrameGenerations(
                    scene: scene.revision, lock: scene.lockGeneration, topology: claim.topology,
                    images: driver.imageResourceRevision(outputID: outputID),
                    clients: driver.clientGenerations(clients), device: claim.device),
                contentRange: contentRange,
                colorPipeline: claim.topology.colorPipeline.flatMap {
                    displayConverts(contentRange) ? nil : $0
                },
                copies: claim.copies, targetHoldsComposition: targetHolds(contentRange)))
        return staleness(of: prepared) == nil ? prepared : nil
    }

    /// Prepare `outputID`'s next frame of the adopted `publication` at once,
    /// on the renderer's thread. See `claimFrame` and `finishFrame`.
    package func prepareFrame(
        outputID: UInt64, adopted publication: ScenePublication, forceFullDamage: Bool = false,
        cursor: CursorComposition = .init(),
        displayConverts: (ContentRange) -> Bool = { _ in false }
    ) -> PreparedFrame? {
        let attempt = frames.start(output: outputID, revision: publication.scene.revision)
        guard
            let claim = claimFrame(
                outputID: outputID, adopted: publication, forceFullDamage: forceFullDamage,
                cursor: cursor, attempt: attempt)
        else {
            frames.end(attempt, .failed(.planning))
            return nil
        }
        return finishFrame(claim.draft(), of: claim, displayConverts: displayConverts)
    }

    /// Whether an output's frame is being prepared.
    package var preparesFrame: Bool { !frameClaims.isEmpty }

    /// Whether `outputID`'s frame is being prepared.
    package func preparesFrame(outputID: UInt64) -> Bool { frameClaims[outputID] != nil }

    /// Whether an output's frame is being prepared or decided on.
    package var awaitsFrame: Bool { !frameClaims.isEmpty || !offeredFrames.isEmpty }

    /// The claimed frame of `outputID` comes to nothing: its output still
    /// lacks what it was to show. `ending` is how its attempt ends, unless it
    /// has.
    func releaseClaim(outputID: UInt64, as ending: FrameEnding = .withdrawn) {
        endAttempt(outputID: outputID, ending)
        guard let claim = endClaim(outputID: outputID) else { return }
        outputPresentationLedger.settle(claim.binding, accepted: false)
        if claim.neededInitialFrame { outputsNeedingInitialFrame.insert(outputID) }
    }

    /// The attempt of `outputID`'s claim ends, whatever becomes of the claim.
    /// The first ending counts.
    func endAttempt(outputID: UInt64, _ ending: FrameEnding) {
        guard let attempt = frameClaims[outputID]?.attempt else { return }
        frameClaims[outputID]?.attempt = nil
        frames.end(attempt, ending)
    }

    /// Take `outputID`'s claim, whose damage the ledger still holds as
    /// offered.
    func endClaim(outputID: UInt64) -> HeldClaim? {
        guard let claim = frameClaims.removeValue(forKey: outputID) else { return nil }
        for id in claim.droppedLayers { frameDriver?.producer.evict(layerId: id) }
        for id in claim.droppedShadows { frameDriver?.producer.evictShadows(layerId: id) }
        return claim
    }

    /// How `outputID` shows its frames now; nil once it is gone.
    private func outputTopology(_ outputID: UInt64) -> OutputTopology? {
        guard var target = outputTargets[outputID] else { return nil }
        target.headroom = outputHeadroom(outputID)
        return OutputTopology(
            binding: outputPresentationLedger.entries[outputID]?.binding, target: target,
            colorPipeline: colorPipeline(outputID: outputID))
    }

    /// Why `frame` may no longer be recorded; nil while nothing that decides
    /// what it may show, or what its composition lacks, has moved on.
    func staleness(of frame: PreparedFrame) -> FrameGenerations.Staleness? {
        guard let driver = frameDriver else { return .device }
        return frame.generations.staleness(
            against: FrameGenerations(
                scene: adoptedRevision, lock: lockCompositionGeneration,
                topology: outputTopology(frame.outputID),
                images: driver.imageResourceRevision(outputID: frame.outputID),
                clients: driver.clientGenerations(frame.generations.clients.keys),
                device: deviceGeneration,
                history: driver.historyGeneration(output: frame.outputID)))
    }
}
