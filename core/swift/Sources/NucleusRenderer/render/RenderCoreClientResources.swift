import NucleusDiagnostics
internal import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Tracy

@MainActor
extension RenderCore {
    /// Allocate a fresh non-zero IOSurface id for a new client surface.
    package func allocSurfaceId() -> UInt32 {
        let id = nextSurfaceId
        nextSurfaceId &+= 1
        if nextSurfaceId == 0 { nextSurfaceId = 1 }
        return id
    }

    func nextGeneration() -> UInt64 {
        let g = nextContentGeneration
        nextContentGeneration &+= 1
        return g
    }
    /// Display `image`, a GPU-imported client image, as the content of
    /// `iosurfaceID`. The GPU owns the import; the client's previous content
    /// retires at the last submission that may sample it.
    package func registerClientSurfaceImage(
        iosurfaceID: UInt64, image: GPU.ClientImage, width: UInt32, height: UInt32,
        contentGeneration: UInt64
    ) -> Bool {
        let commitInstant = telemetryClock.now
        func fail(_ stage: String) -> Bool {
            NucleusLogger(subsystem: "surface-texture").error(
                "failed stage=\(stage) id=\(iosurfaceID) size=\(width)x\(height)")
            return false
        }
        guard iosurfaceID != 0 else { return fail("invalid-id") }
        guard let driver = frameDriver else { return fail("missing-frame-driver") }
        // Client commits, frame recording, and submission are all MainActor
        // serialized. The old backing's last possible use is therefore the most
        // recent submission, not a hypothetical future frame. Retiring at
        // lastSubmittedSerial also guarantees release when replacement is the last
        // commit and no later frame is submitted.
        let retirement = ClientResourceRetirement.atMutation(
            lastSubmittedSerial: lastSubmittedSerial)
        guard
            let wrapped = unsafe gpu.importClientImage(
                image, forClientSurface: iosurfaceID, recorder: driver.recorder,
                retiringPreviousAt: retirement.submissionSerial)
        else { return fail("gpu-import") }
        unsafe driver.registry.register(
            key: .clientSurface(iosurfaceID), image: wrapped,
            width: Int32(width), height: Int32(height), contentRevision: contentGeneration)
        _ = pendingShmUploads.remove(iosurfaceID)
        stagedShmUploads[iosurfaceID] = nil
        clientUploadStats.pendingBytes = pendingShmUploads.byteCount
        if let old = unsafe clientUploadTextures.removeValue(forKey: iosurfaceID) {
            unsafe retiredClientUploadTextures.append(
                (
                    retirement.submissionSerial,
                    old
                ))
        }
        clientCommitInstants[iosurfaceID] = commitInstant
        return true
    }

    /// The content generation for a fresh client upload.
    package func freshContentGeneration() -> UInt64 { nextGeneration() }

    /// Copy and coalesce a client SHM update. GPU allocation/upload is deliberately
    /// deferred to `renderReady`, outside Wayland dispatch.
    @discardableResult
    package func registerSurfaceShm(
        iosurfaceID: UInt64, pixels: Span<UInt8>,
        width: UInt32, height: UInt32, drmFormat: UInt32, stride: UInt32
    ) -> Bool {
        let commitInstant = telemetryClock.now
        guard iosurfaceID != 0, frameDriver != nil else { return false }
        guard
            let conversion = convertClientShmToRGBAWithMetrics(
                pixels: pixels, width: width, height: height, drmFormat: drmFormat, stride: stride)
        else { return false }
        let pending = PendingShmUpload(
            pixels: conversion.pixels,
            width: Int32(width),
            height: Int32(height),
            generation: nextGeneration())
        if pendingShmUploads.enqueue(pending, for: iosurfaceID) {
            clientUploadStats.coalesced &+= 1
        }
        clientUploadStats.enqueued &+= 1
        clientUploadStats.fullSizeOwnedAllocations &+=
            conversion.metrics.fullSizeOwnedAllocations
        clientUploadStats.ownedAllocationBytes &+=
            conversion.metrics.ownedAllocationBytes
        clientUploadStats.bytesCopied &+=
            conversion.metrics.bytesCopied
        clientUploadStats.pendingBytes = pendingShmUploads.byteCount
        clientCommitInstants[iosurfaceID] = commitInstant
        return true
    }

    func drainPendingShmUploads() {
        guard !pendingShmUploads.isEmpty, let driver = frameDriver else { return }
        let uploads = pendingShmUploads.drain()
        clientUploadStats.pendingBytes = 0
        for (iosurfaceID, pending) in uploads {
            materializeShmUpload(
                pending,
                iosurfaceID: iosurfaceID,
                driver: driver)
        }
    }

    /// Materialize only one queued SHM generation for a transition capture. A
    /// close/tile on one surface must not turn Wayland dispatch into a bulk upload
    /// of unrelated clients.
    func drainPendingShmUpload(iosurfaceID: UInt64) {
        guard let driver = frameDriver,
            let pending = pendingShmUploads.remove(iosurfaceID)
        else { return }
        clientUploadStats.pendingBytes = pendingShmUploads.byteCount
        materializeShmUpload(
            pending,
            iosurfaceID: iosurfaceID,
            driver: driver)
    }

    func materializeShmUpload(
        _ pending: PendingShmUpload,
        iosurfaceID: UInt64,
        driver: FrameDriver
    ) {
        guard
            let texture = unsafe driver.stageClientUpload(
                replacing: clientUploadTextures[iosurfaceID],
                pixels: pending.pixels,
                width: pending.width,
                height: pending.height)
        else {
            clientUploadStats.failed &+= 1
            return
        }
        let image = unsafe texture.image()
        guard unsafe image.isValid() else {
            clientUploadStats.failed &+= 1
            return
        }
        stagedShmUploads[iosurfaceID] = unsafe StagedShmUpload(
            pending: pending,
            texture: texture,
            image: image)
    }

    func commitStagedShmUploads(submissionSerial: UInt64) {
        for (iosurfaceID, staged) in stagedShmUploads {
            // Switching from an imported image to SHM retires the import only
            // after the recording containing the upload was accepted.
            gpu.retireClientImage(forClientSurface: iosurfaceID, at: submissionSerial)
            if let old = unsafe clientUploadTextures.updateValue(
                staged.texture,
                forKey: iosurfaceID)
            {
                unsafe retiredClientUploadTextures.append(
                    (
                        submissionSerial,
                        old
                    ))
            }
            unsafe frameDriver?.registry.register(
                key: .clientSurface(iosurfaceID),
                image: staged.image,
                width: staged.pending.width,
                height: staged.pending.height,
                contentRevision: staged.pending.generation)
            clientUploadStats.uploaded &+= 1
        }
        stagedShmUploads.removeAll(keepingCapacity: true)
    }

    func rollbackStagedShmUploads() {
        for (iosurfaceID, staged) in stagedShmUploads {
            if pendingShmUploads.enqueue(
                staged.pending,
                for: iosurfaceID)
            {
                clientUploadStats.coalesced &+= 1
            }
        }
        stagedShmUploads.removeAll(keepingCapacity: true)
        clientUploadStats.pendingBytes = pendingShmUploads.byteCount
    }
    /// Drop a client surface's imported texture (surface destroyed / content
    /// detached). Evicts the registry entry and retires the GPU import.
    package func releaseSurfaceTexture(iosurfaceID: UInt64) {
        clientCommitInstants[iosurfaceID] = nil
        _ = frameDriver?.registry.release(.clientSurface(iosurfaceID))
        _ = pendingShmUploads.remove(iosurfaceID)
        stagedShmUploads[iosurfaceID] = nil
        clientUploadStats.pendingBytes = pendingShmUploads.byteCount
        if let old = unsafe clientUploadTextures.removeValue(forKey: iosurfaceID) {
            let retirement = ClientResourceRetirement.atMutation(
                lastSubmittedSerial: lastSubmittedSerial)
            unsafe retiredClientUploadTextures.append(
                (
                    retirement.submissionSerial,
                    old
                ))
        }
        gpu.releaseClientSurface(
            iosurfaceID,
            at: ClientResourceRetirement.atMutation(
                lastSubmittedSerial: lastSubmittedSerial
            ).submissionSerial)
    }
}
