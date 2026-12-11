import Glibc
import NucleusAppHostProtocols
import NucleusDiagnostics
import NucleusLinuxAccessibility
import NucleusLinuxReactor
internal import NucleusSessionProtocol
internal import NucleusShellProduct
internal import NucleusUI
import NucleusUIEmbedder
internal import NucleusWindowClientInput
import NucleusWindowClientPasteboard
internal import NucleusWindowClientRender
import NucleusWindowClientRuntime
internal import NucleusWindowClientWayland
import WaylandClient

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
        let displayFileDescriptor = client.fd
        var displayNeedsWrite = false
        var counters = ShellLoopCounters()

        while running {
            guard let preparation = client.prepareRead() else {
                Self.log.error("nucleus-shell: Wayland read preparation failed")
                break
            }
            guard flushDisplay(needsWrite: &displayNeedsWrite) else {
                preparation.read.cancel()
                break
            }
            let waitPlan = makeReactorWaitPlan(
                displayFileDescriptor: displayFileDescriptor,
                displayNeedsWrite: displayNeedsWrite,
                nowNanoseconds: monotonicNowNs())

            let batch: LinuxReactorBatch
            do {
                batch = try await reactor.wait(
                    interests: waitPlan.interests,
                    timeoutNanoseconds: waitPlan.timeoutNanoseconds)
            } catch {
                preparation.read.cancel()
                Self.log.error("nucleus-shell: host reactor failed: \(error)")
                break
            }
            counters.record(batch)

            let outcome = dispatchReactorBatch(
                batch,
                preparedDisplayRead: preparation.read,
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

    func flushDisplay(needsWrite: inout Bool) -> Bool {
        let result = client.flush()
        let disposition = NucleusWindowClientFlushDisposition.classify(
            result: result,
            error: errno)
        switch disposition {
        case .flushed:
            needsWrite = false
            return true
        case .needsWrite:
            needsWrite = true
            return true
        case .disconnected(let error):
            client.markCompositorDisconnected()
            Self.log.error(
                "nucleus-shell: Wayland flush failed: "
                    + (unsafe String(cString: strerror(error))))
            return false
        }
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
        guard renderWorkDue, let target = engine.earliestDueTarget else {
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
                if let surface = engine.earliestDueSurfaceID {
                    engine.noteFrameInput(frame.inputTimestampsNanoseconds, forSurface: surface)
                }
                _ = accessibilityBridge?.publish()
                if startupFrameDiagnosticsRemaining > 0 {
                    Self.log.info(
                        "nucleus-shell: scene published windows="
                            + "\(inputScene.windows.count) "
                            + "roots=\(frame.published.visualContent.count)")
                }
            } catch {
                Self.log.error(
                    "nucleus-shell: native scene publication failed: \(error)")
            }
        }

        // External frames awaiting release and layer animations continue past
        // this frame; the scene asks for its own next frame while it animates.
        if engine.externalImages.awaitingRelease || engine.core.store.hasActiveAnimations {
            renderWorkDue = true
        }
        let postedOutputIDs = engine.renderDueSurfaces(
            ticking: renderWorkDue ? [engine.surfaceIDs] : [])
        if engine.deviceLost {
            Self.log.error(
                "nucleus-shell: renderer device lost; terminating client")
            running = false
            return
        }
        noteStartupPresentations(postedOutputIDs)
        if startupFrameDiagnosticsRemaining > 0 {
            startupFrameDiagnosticsRemaining -= 1
            Self.log.info(
                "nucleus-shell: render turn posted_outputs="
                    + "\(postedOutputIDs.sorted())")
        }
        counters.recordRenderedFrame()
    }

    private func noteStartupPresentations(
        _ postedOutputIDs: Set<UInt64>
    ) {
        guard readinessReporter != nil, !postedOutputIDs.isEmpty,
            policyChannel == nil || policyReady,
            let surfaceRegistry
        else { return }

        let liveOutputIDs = Set(client.outputs.keys)
        let wallpapers = wallpaperSurfaces.values.map { record in
            NucleusWindowClientStartupSurface(
                outputID: record.outputID,
                surfaceID: UInt64(record.surfaceID),
                renderOutputID: surfaceRegistry.renderOutputID(
                    for: record.surfaceID),
                contentReady: record.product.imageView.image.map {
                    engine.imageResidency(for: $0.id) == .resident
                } ?? false)
        }
        let bars = barSurfaces.values.map { record in
            NucleusWindowClientStartupSurface(
                outputID: record.outputID,
                surfaceID: UInt64(record.surfaceID),
                renderOutputID: surfaceRegistry.renderOutputID(
                    for: record.surfaceID),
                contentReady: true)
        }
        guard
            startupReadiness.observe(
                postedRenderOutputIDs: postedOutputIDs,
                liveOutputIDs: liveOutputIDs,
                wallpapers: wallpapers,
                bars: bars),
            let reporter = readinessReporter
        else { return }

        do {
            try reporter.report(.shellReady)
            readinessReporter = nil
            Self.log.info(
                "nucleus-shell: rendered shell ready outputs="
                    + "\(liveOutputIDs.count)")
        } catch {
            Self.log.error(
                "nucleus-shell: session supervisor readiness failed: \(error)")
            readinessReporter = nil
            running = false
        }
    }

    /// The shell's log.
    static let log = NucleusLogger(subsystem: "shell")
}
