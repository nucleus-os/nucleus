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
            submitPendingClientUploads(for: [clientSurfaceID])
            guard clientSurfaceID != 0,
                let driver = frameDriver,
                let source = unsafe driver.registry.resolve(.clientSurface(clientSurfaceID)),
                unsafe source.isValid()
            else { return false }
            let width = unsafe source.width()
            let height = unsafe source.height()
            guard width > 0, height > 0 else { return false }

            let revision = nextSnapshotContentRevision
            nextSnapshotContentRevision &+= 1
            if nextSnapshotContentRevision == 0 {
                nextSnapshotContentRevision = 1
            }
            guard
                let textureHandle = unsafe SnapshotCapture.captureDeviceRect(
                    recorder: driver.recorder,
                    source: source,
                    srcX: 0,
                    srcY: 0,
                    width: width,
                    height: height,
                    into: driver.registry,
                    contentRevision: revision)
            else { return false }

            // Submit as standalone ordered GPU work. A closing client can destroy
            // its surface immediately after capture while serial retirement keeps
            // the source backing alive until this copy finishes.
            frameSerial &+= 1
            let captureSerial = frameSerial
            let submission = unsafe driver.submitRecording { recording in
                unsafe gpu.submitOffscreen(
                    recording,
                    waitingOnClientSurfaces: [clientSurfaceID],
                    submissionSerial: captureSerial)
            }
            guard let submission, acceptGraphiteSubmission(submission) else {
                // The copy never ran: the texture holds nothing.
                _ = driver.registry.release(.renderer(textureHandle))
                return false
            }
            lastSubmittedSerial = captureSerial

            snapshots.fill(
                snapshot, with: RenderModel.TextureHandle(raw: textureHandle),
                size: Bounds(w: Float(width), h: Float(height)),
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
        for texture in retired { _ = driver.registry.release(.renderer(texture.raw)) }
        snapshotTelemetry.retirements &+= UInt64(retired.count)
        Trace.plot("swift.nucleus.renderer.snapshot_retirements", snapshotTelemetry.retirements)
        Trace.plot("swift.nucleus.renderer.live_snapshots", UInt64(snapshots.liveCount))
    }
}
