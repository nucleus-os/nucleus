internal import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
package import RenderModel
import SkiaGraphiteBridge
import Tracy

extension RenderCore {
    // MARK: - Snapshots

    /// Copy the current client-surface image into a renderer-owned immutable
    /// texture and fill the reserved `snapshot` with it. The copy is queued on
    /// the renderer's graphics queue under its own submission serial. Callers may
    /// retire the client's surface reference immediately: normal serial-based GPU
    /// retirement keeps the source backing alive until the copy completes.
    /// False leaves `snapshot` without a picture.
    package func captureSurfaceSnapshot(
        _ snapshot: SnapshotHandle, of clientSurfaceID: UInt64
    ) -> Bool {
        Trace.zone("renderer.snapshot_capture", color: Trace.Color.blue) {
            releaseRetiredSnapshots()
            snapshotTelemetry.captureAttempts &+= 1
            Trace.plot(
                "swift.nucleus.renderer.snapshot_capture_attempts",
                snapshotTelemetry.captureAttempts)
            var succeeded = false
            defer {
                if !succeeded {
                    snapshotTelemetry.capturesFailed &+= 1
                    Trace.plot(
                        "swift.nucleus.renderer.snapshot_capture_failures",
                        snapshotTelemetry.capturesFailed)
                }
            }
            // The latest content may still wait for a frame because no output
            // was ready, or none of the core's shows it. Transfer it before
            // resolving the transition boundary.
            clientContentSource?.provideClientContent([clientSurfaceID], forOutput: nil)
            guard submitPendingClientUploads(for: [clientSurfaceID]), clientSurfaceID != 0,
                hasQueueRoom, let driver = frameDriver,
                let source = unsafe driver.clients.image(of: clientSurfaceID)
            else { return false }
            // Submit as standalone ordered GPU work. A closing client can destroy
            // its surface immediately after capture while serial retirement keeps
            // the source backing alive until this copy finishes.
            // Its buffer's format does not say what colors it declares.
            let range: ContentRange =
                driver.clients.isExtendedRange(clientSurfaceID) ? .extended : .standard
            let copied: UInt64?
            if let composer {
                copied = unsafe composed(
                    clientSurfaceID,
                    CompositionFormat(width: source.width(), height: source.height(), range: range),
                    into: driver.snapshots, by: composer)
            } else {
                copied = unsafe draw(source, range, of: clientSurfaceID, with: driver)
            }
            guard let copy = copied else { return false }

            snapshots.fill(
                snapshot, with: RenderModel.TextureHandle(raw: copy),
                size: Bounds(w: Float(unsafe source.width()), h: Float(unsafe source.height())),
                provenance: .renderTexture, retiringInto: driver.retiredSnapshots)
            Trace.plot(
                "swift.nucleus.renderer.live_snapshots",
                UInt64(snapshots.liveCount))
            succeeded = true
            snapshotTelemetry.capturesSucceeded &+= 1
            Trace.plot(
                "swift.nucleus.renderer.snapshot_captures",
                snapshotTelemetry.capturesSucceeded)
            return true
        }
    }

    /// Have Graphite copy `source`, which `client` shows in colors of `range`.
    /// Returns the copy's name, or nil when nothing was submitted.
    private func draw(
        _ source: nucleus.skia.Image, _ range: ContentRange, of client: UInt64,
        with driver: FrameDriver
    ) -> UInt64? {
        guard
            let copy = unsafe driver.snapshots.copy(
                source, range: range, recorder: driver.recorder)
        else { return nil }
        let submitted = unsafe submitRecording(of: driver) { recording, serial in
            unsafe gpu.submitOffscreen(
                recording, waitingOnClientSurfaces: [client], submissionSerial: serial)
        }
        guard submitted == nil else { return copy }
        // The copy never ran: the texture holds nothing.
        driver.snapshots.release(copy)
        return nil
    }

    /// Have `composer` copy what `client` shows into an image of `format` that
    /// `snapshots` keeps. Returns the copy's name, or nil when nothing was
    /// submitted.
    private func composed(
        _ client: UInt64, _ format: CompositionFormat, into snapshots: SnapshotImages,
        by composer: any FrameComposer<GPU.FrameTarget>
    ) -> UInt64? {
        guard format.width > 0, format.height > 0,
            let made = snapshots.make(format, by: { composer.makeKept(format) })
        else { return nil }
        let copy = FrameGraph.Copy(
            id: made.name,
            source: RegionRect(x: 0, y: 0, width: format.width, height: format.height),
            width: format.width, height: format.height)
        let submitted = compose(
            [ComposerCopy(copy, into: .kept(made.image), cursor: nil)], of: .client(client),
            with: composer)
        if let submitted, submitted.drawn.failed.isEmpty { return made.name }
        // The image holds nothing.
        snapshots.release(made.name)
        return nil
    }

    /// Whether `releaseRetiredSnapshots` has textures to release.
    package var hasRetiredSnapshots: Bool { frameDriver?.retiredSnapshots.isEmpty == false }

    /// Release the snapshots nothing shows any more. Whoever shows one may
    /// let go of it on any thread, and only the renderer's owner may release
    /// its texture. Planning a frame and taking a snapshot do this; a host
    /// that does neither for a while calls it.
    package func releaseRetiredSnapshots() {
        guard let driver = frameDriver else { return }
        let retired = driver.retiredSnapshots.take()
        guard !retired.isEmpty else { return }
        for texture in retired { driver.snapshots.release(texture.raw) }
        snapshotTelemetry.retirements &+= UInt64(retired.count)
        Trace.plot("swift.nucleus.renderer.snapshot_retirements", snapshotTelemetry.retirements)
        Trace.plot("swift.nucleus.renderer.live_snapshots", UInt64(snapshots.liveCount))
    }
}
