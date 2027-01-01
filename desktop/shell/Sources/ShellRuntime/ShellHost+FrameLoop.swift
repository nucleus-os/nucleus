import BitmeadowDiagnostics
import LinuxAccessibility
import LinuxReactor
internal import BitmeadowSessionProtocol
internal import ShellProduct
internal import BitmeadowUI
import UIEmbedder
internal import WindowClientInput
import WindowClientPasteboard
internal import WindowClientRender
import WindowClientRuntime
internal import BitmeadowWindowClientWayland

@MainActor
extension ShellHost {
    /// The shell's scene asked for a frame: input it holds, a view's change,
    /// an animation, or a layer commit.
    func frameRequested() {
        requestRender()
        renderWake.signalRenderWork()
    }

    func requestRender() {
        renderWorkDue = true
    }

    func loop() async {
        var counters = ShellLoopCounters()

        while running {
            let waitPlan = makeReactorWaitPlan(
                nowNanoseconds: monotonicNowNs())

            engine.awaitsFrame = renderWorkDue
            let batch: LinuxReactorBatch
            do {
                batch = try await reactor.wait(
                    interests: waitPlan.interests,
                    timeoutNanoseconds: waitPlan.timeoutNanoseconds)
            } catch {
                Self.log.error("bitmeadow-shell: host reactor failed: \(error)")
                break
            }
            counters.record(batch)

            let outcome = dispatchReactorBatch(
                batch,
                nowNanoseconds: monotonicNowNs())
            if outcome.shouldStop { break }

            _ = processUnsignaledReactorSources(after: outcome)
            serviceExpiredTransfers()
            advanceInputDeadlines()
            refreshClock(nowNanoseconds: monotonicNowNs())
            renderFrameIfDue(counters: &counters)
        }
        endScene()
    }

    func serviceExpiredTransfers() {
        let nowNanoseconds = monotonicNowNs()
        pasteboardAdapter?.expireTransfers(nowNanoseconds: nowNanoseconds)
        dragDropAdapter?.expireTransfers(nowNanoseconds: nowNanoseconds)
    }

    func advanceInputDeadlines() {
        let nowNanoseconds = monotonicNowNs()
        if inputRouter?.nanosecondsUntilNextRepeat(nowNs: nowNanoseconds) == 0 {
            inputRouter?.advanceKeyRepeat(nowNs: nowNanoseconds)
            requestRender()
        }
        if inputScene?.nanosecondsUntilToolTip(
            atNanoseconds: nowNanoseconds) == 0
        {
            inputScene?.updateToolTip(atNanoseconds: nowNanoseconds)
            requestRender()
        }
    }

    /// Render when the shell has work and a surface's frame clock is due.
    /// Each surface's clock is its `wl_surface.frame` callbacks, so the shell
    /// renders a surface at most once per presentation the compositor makes
    /// of it, and not at all while the compositor shows it nowhere.
    func renderFrameIfDue(counters: inout ShellLoopCounters) {
        guard !engine.deviceLost else { running = false; return }
        guard renderWorkDue else {
            counters.recordIdleWake()
            return
        }
        let targets = engine.frameTargets()
        guard
            let (surface, target) = targets.min(by: {
                ($0.value.presentationNanoseconds, $0.key) < (
                    $1.value.presentationNanoseconds, $1.key
                )
            })
        else {
            counters.recordIdleWake()
            return
        }

        renderWorkDue = false

        // The shell's one scene spans every surface: it runs its frame at the
        // earliest due surface's target, and each surface renders its layer
        // animations at its own.
        if let inputScene {
            do {
                let frame = try inputScene.runFrame(
                    FrameTime(
                        targetPresentationNanoseconds: target.presentationNanoseconds,
                        deadlineNanoseconds: target.deadlineNanoseconds,
                        refreshIntervalNanoseconds: target.refreshIntervalNanoseconds))
                surfaceRegistry?.updatePublishedScene(frame.published)
                engine.noteFrameInput(frame.inputTimestampsNanoseconds, forSurface: surface)
                if startupFrameDiagnosticsRemaining > 0 {
                    Self.log.info(
                        "bitmeadow-shell: scene published windows="
                            + "\(inputScene.windows.count) "
                            + "roots=\(frame.published.visualContent.count)")
                }
            } catch {
                Self.log.error(
                    "bitmeadow-shell: native scene publication failed: \(error)")
            }
        }

        // External frames awaiting release continue past this frame; the scene
        // asks for its own next frame while it has work for one.
        if engine.externalImages.awaitingRelease { renderWorkDue = true }
        if readinessReporter != nil {
            engine.watchedImages = Set(
                wallpaperSurfaces.values.compactMap { $0.product.imageView.image?.id })
            engine.onPosted = { [weak self] id, resident in
                self?.noteStartupPresentations([id], resident: resident)
            }
        }
        engine.renderDueSurfaces(
            targets: targets,
            ticking: renderWorkDue ? [engine.surfaceIDs] : [])
        // The renderer runs layer animations by itself, up to the end of each.
        if let end = retainedStore.nextAnimationEndNanoseconds {
            inputScene?.uiContext.requestFrame(at: end)
        }
        if engine.deviceLost {
            Self.log.error(
                "bitmeadow-shell: renderer device lost; terminating client")
            running = false
            return
        }
        // After the frame, which no assistive technology may delay.
        accessibilityBridge?.publish()
        counters.recordRenderedFrame()
    }

    private func noteStartupPresentations(
        _ postedOutputIDs: Set<UInt64>, resident: Set<UInt64>
    ) {
        guard readinessReporter != nil, !postedOutputIDs.isEmpty,
            policyChannel == nil || policyReady,
            let surfaceRegistry
        else { return }

        // While the session is locked its displays show the lock screens
        // alone, so no wallpaper or bar can finish its first frames.
        if startsLocked, let lockController, lockController.isRequested {
            if startupReadiness.observe(
                postedRenderOutputIDs: postedOutputIDs,
                liveOutputIDs: Set(client.outputs.keys),
                required: [lockController.startupSurfaces])
            {
                reportReady()
            }
            return
        }

        let wallpapers = wallpaperSurfaces.values.map { record in
            BitmeadowWindowClientStartupSurface(
                outputID: record.outputID,
                surfaceID: UInt64(record.surfaceID),
                renderOutputID: surfaceRegistry.renderOutputID(
                    for: record.surfaceID),
                contentReady: record.product.imageView.image.map {
                    resident.contains($0.id)
                } ?? false)
        }
        let bars = barSurfaces.values.map { record in
            BitmeadowWindowClientStartupSurface(
                outputID: record.outputID,
                surfaceID: UInt64(record.surfaceID),
                renderOutputID: surfaceRegistry.renderOutputID(
                    for: record.surfaceID),
                contentReady: true)
        }
        if startupReadiness.observe(
            postedRenderOutputIDs: postedOutputIDs,
            liveOutputIDs: Set(client.outputs.keys),
            required: [wallpapers, bars])
        {
            reportReady()
        }
    }

    /// Tell the supervisor, once, that the shell shows all it can.
    func reportReady() {
        guard let reporter = readinessReporter else { return }
        engine.onPosted = nil
        engine.watchedImages.removeAll()
        do {
            try reporter.report(.shellReady)
            readinessReporter = nil
            Self.log.info(
                "bitmeadow-shell: rendered shell ready outputs="
                    + "\(client.outputs.count) locked=\(startsLocked)")
        } catch {
            Self.log.error(
                "bitmeadow-shell: session supervisor readiness failed: \(error)")
            readinessReporter = nil
            running = false
        }
    }

    /// The shell's log.
    static let log = BitmeadowLogger(subsystem: "shell")
}
