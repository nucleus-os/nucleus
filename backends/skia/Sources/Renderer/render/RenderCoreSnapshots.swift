package import RenderModel
import SkiaGraphiteBridge
import Tracy

@MainActor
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
            // The latest upload may still wait for a frame because no output
            // was ready. Transfer it before resolving the transition boundary.
            submitPendingClientUploads(only: clientSurfaceID)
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
                provenance: .renderTexture
            ) { [weak self, weak driver] texture in
                // An off-actor final release can arrive after device replacement.
                // Handles are local to the driver that registered this image.
                guard let self, let driver, self.frameDriver === driver else { return }
                _ = driver.registry.release(.renderer(texture.raw))
                self.snapshotTelemetry.retirements &+= 1
                Trace.plot(
                    "swift.nucleus.renderer.snapshot_retirements",
                    self.snapshotTelemetry.retirements)
                Trace.plot(
                    "swift.nucleus.renderer.live_snapshots", UInt64(self.snapshots.liveCount))
            }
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
}
