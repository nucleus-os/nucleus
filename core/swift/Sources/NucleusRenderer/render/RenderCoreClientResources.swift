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
        let shown = unsafe shownImage(wrapped, iosurfaceID: iosurfaceID)
        unsafe driver.registry.register(
            key: .clientSurface(iosurfaceID), image: shown.image,
            width: Int32(width), height: Int32(height), contentRevision: contentGeneration,
            extendedRange: shown.extendedRange)
        _ = pendingShmUploads.remove(iosurfaceID)
        stagedShmUploads[iosurfaceID] = nil
        clientUploadStats.pendingBytes = pendingShmUploads.byteCount
        dropPendingClientUpload(iosurfaceID: iosurfaceID)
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

    /// Retain and coalesce a client SHM update. GPU allocation/upload is deliberately
    /// deferred to `renderReady`, outside Wayland dispatch.
    @discardableResult
    package func registerSurfaceShm(
        iosurfaceID: UInt64, image: ClientShmImage
    ) -> Bool {
        let commitInstant = telemetryClock.now
        guard iosurfaceID != 0, frameDriver != nil else { return false }
        let pending = PendingShmUpload(image: image, generation: nextGeneration())
        if pendingShmUploads.enqueue(pending, for: iosurfaceID) {
            clientUploadStats.coalesced &+= 1
        }
        clientUploadStats.enqueued &+= 1
        if image.copiedBytes > 0 {
            clientUploadStats.fullSizeOwnedAllocations &+= 1
            clientUploadStats.ownedAllocationBytes &+= UInt64(image.copiedBytes)
            clientUploadStats.bytesCopied &+= UInt64(image.copiedBytes)
        }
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
                image: pending.image)
        else {
            clientUploadStats.failed &+= 1
            return
        }
        clientUploadStats.stagedBytes &+=
            UInt64(pending.image.width) * UInt64(pending.image.height) * 4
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
            let shown = unsafe shownImage(staged.image, iosurfaceID: iosurfaceID)
            unsafe frameDriver?.registry.register(
                key: .clientSurface(iosurfaceID),
                image: shown.image,
                width: staged.pending.image.width,
                height: staged.pending.image.height,
                contentRevision: staged.pending.generation,
                extendedRange: shown.extendedRange)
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

    // MARK: - Uploads the GPU owner transfers

    /// Storage of `byteCount` bytes for a client image, which a writer
    /// outside the renderer fills before `registerClientUpload` takes it, or
    /// nil when the GPU owner stages none.
    package func makeClientStaging(byteCount: Int) -> (any ClientStaging)? {
        gpu.makeClientStaging(byteCount: byteCount)
    }

    /// Display `upload` as the content of `iosurfaceID` from the next frame.
    /// The transfer waits for that frame, outside Wayland dispatch; a newer
    /// upload for the surface replaces one still waiting. The upload's
    /// receipt says what became of it.
    @discardableResult
    package func registerClientUpload(iosurfaceID: UInt64, upload: ClientUpload) -> Bool {
        let commitInstant = telemetryClock.now
        guard iosurfaceID != 0, frameDriver != nil else {
            upload.receipt.resolve(.refused)
            return false
        }
        let pending = PendingClientUpload(upload: upload, generation: nextGeneration())
        if let replaced = pendingClientUploads.updateValue(pending, forKey: iosurfaceID) {
            clientUploadStats.coalesced &+= 1
            clientUploadStats.pendingBytes &-= replaced.upload.transferBytes
        }
        clientUploadStats.enqueued &+= 1
        clientUploadStats.pendingBytes &+= upload.transferBytes
        clientCommitInstants[iosurfaceID] = commitInstant
        return true
    }

    /// Transfer the waiting uploads into their surfaces' textures in one
    /// submission, ahead of the frame that samples them, and show those
    /// textures. With `iosurfaceID`, only that surface's upload: a transition
    /// capture of one surface must not transfer every client's image.
    ///
    /// A submitted transfer stands whatever becomes of the frame after it, so
    /// the surfaces show their new content from here on.
    func submitPendingClientUploads(only iosurfaceID: UInt64? = nil) {
        guard !pendingClientUploads.isEmpty, let driver = frameDriver else { return }
        var uploads: [(id: UInt64, pending: PendingClientUpload)] = []
        if let iosurfaceID {
            guard let pending = pendingClientUploads.removeValue(forKey: iosurfaceID) else {
                return
            }
            uploads.append((iosurfaceID, pending))
        } else {
            uploads = pendingClientUploads.map { ($0.key, $0.value) }
            pendingClientUploads.removeAll(keepingCapacity: true)
        }
        // The previous content's last possible use is the most recent
        // submission, as for a GPU import.
        let retirement = ClientResourceRetirement.atMutation(
            lastSubmittedSerial: lastSubmittedSerial)
        var staged: [StagedClientUpload] = []
        for (id, pending) in uploads {
            clientUploadStats.pendingBytes &-= pending.upload.transferBytes
            guard
                let image = unsafe gpu.stageClientUpload(
                    pending.upload, forClientSurface: id, recorder: driver.recorder,
                    retiringPreviousAt: retirement.submissionSerial)
            else {
                pending.upload.receipt.resolve(.refused)
                clientUploadStats.failed &+= 1
                continue
            }
            unsafe staged.append(
                StagedClientUpload(iosurfaceID: id, pending: pending, image: image))
        }
        guard !staged.isEmpty else { return }
        guard gpu.submitClientUploads() else {
            // Nothing reached the queue. The uploads wait for the next frame.
            for entry in staged {
                pendingClientUploads[entry.iosurfaceID] = entry.pending
                clientUploadStats.pendingBytes &+= entry.pending.upload.transferBytes
                clientUploadStats.failed &+= 1
            }
            return
        }
        for entry in staged {
            let id = entry.iosurfaceID
            let upload = entry.pending.upload
            upload.receipt.resolve(.accepted)
            // A surface switching from a GPU import or a Graphite upload
            // stops displaying it with this submission.
            gpu.retireClientImage(forClientSurface: id, at: retirement.submissionSerial)
            _ = pendingShmUploads.remove(id)
            stagedShmUploads[id] = nil
            if let old = unsafe clientUploadTextures.removeValue(forKey: id) {
                unsafe retiredClientUploadTextures.append((retirement.submissionSerial, old))
            }
            let shown = unsafe shownImage(entry.image, iosurfaceID: id)
            unsafe driver.registry.register(
                key: .clientSurface(id), image: shown.image,
                width: upload.width, height: upload.height,
                contentRevision: entry.pending.generation,
                extendedRange: shown.extendedRange)
            clientUploadStats.stagedBytes &+= upload.transferBytes
            clientUploadStats.uploaded &+= 1
        }
    }

    /// Forget `iosurfaceID`'s waiting upload: the surface is gone or shows
    /// other content.
    private func dropPendingClientUpload(iosurfaceID: UInt64) {
        guard let pending = pendingClientUploads.removeValue(forKey: iosurfaceID) else { return }
        pending.upload.receipt.resolve(.refused)
        clientUploadStats.pendingBytes &-= pending.upload.transferBytes
    }

    /// Drop a client surface's imported texture (surface destroyed / content
    /// detached). Evicts the registry entry and retires the GPU import.
    package func releaseSurfaceTexture(iosurfaceID: UInt64) {
        clientCommitInstants[iosurfaceID] = nil
        clientColorSpaces[iosurfaceID] = nil
        _ = frameDriver?.registry.release(.clientSurface(iosurfaceID))
        dropPendingClientUpload(iosurfaceID: iosurfaceID)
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

    /// Read `iosurfaceID`'s buffers in `space`; nil or sRGB reads them as
    /// the working space. Applies to the buffer it shows now and every later
    /// one. Returns false, reading them as sRGB, when the renderer cannot
    /// convert from `space`.
    @discardableResult
    package func setClientSurfaceColorSpace(iosurfaceID: UInt64, _ space: SurfaceColorSpace?)
        -> Bool
    {
        let wanted = space?.isSRGB == true ? nil : space
        guard clientColorSpaces[iosurfaceID]?.space != wanted else { return true }
        var converted = true
        if let wanted, let skia = wanted.skiaColorSpace() {
            clientColorSpaces[iosurfaceID] = ClientSurfaceColor(space: wanted, skia: skia)
        } else {
            converted = wanted == nil
            clientColorSpaces[iosurfaceID] = nil
        }
        let key = TextureRegistryKey.clientSurface(iosurfaceID)
        guard let registry = frameDriver?.registry, let current = unsafe registry.resolve(key)
        else { return converted }
        let skia = clientColorSpaces[iosurfaceID]?.skia ?? SurfaceColorSpace.sRGB.skiaColorSpace()
        guard let skia else { return converted }
        let image = unsafe current.withColorSpace(skia)
        guard unsafe image.isValid() else { return converted }
        unsafe registry.replaceImage(
            key, with: image, contentRevision: nextGeneration(),
            extendedRange: clientColorSpaces[iosurfaceID] != nil)
        return converted
    }

    /// `image` as `iosurfaceID`'s declared color space reads it, and whether
    /// sampling it yields colors beyond sRGB.
    func shownImage(_ image: nucleus.skia.Image, iosurfaceID: UInt64)
        -> (image: nucleus.skia.Image, extendedRange: Bool)
    {
        guard let color = clientColorSpaces[iosurfaceID] else {
            return unsafe (image, image.isExtendedRange())
        }
        let tagged = unsafe image.withColorSpace(color.skia)
        return unsafe tagged.isValid() ? (tagged, true) : (image, image.isExtendedRange())
    }
}

/// A client surface's declared color space and the Skia space it samples in.
@safe struct ClientSurfaceColor {
    var space: SurfaceColorSpace
    var skia: nucleus.skia.ColorSpace
}
