internal import FrameExecution
package import NucleusGraphics
package import NucleusRendering
import NucleusDiagnostics
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

/// Keeps client content outside a `RenderCore` until something the core
/// draws reads it, so a core imports and uploads only what it shows.
package protocol ClientContentSource: AnyObject {
    /// Give the core the newest content of each of `clientSurfaceIDs` it
    /// does not hold yet, before it reads them. `outputID` names the output
    /// whose frame reads them; nil for a read no frame makes, such as a copy
    /// of one window's layers or a snapshot.
    func provideClientContent(_ clientSurfaceIDs: [UInt64], forOutput outputID: UInt64?)
}

extension RenderCore {
    /// Allocate a fresh non-zero client surface id for a new client surface.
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
    /// `clientSurfaceID`. The GPU owns the import; the client's previous content
    /// retires at the last submission that may sample it. `content` is the
    /// client's own name for it, which a frame's contributions report.
    package func registerClientSurfaceImage(
        clientSurfaceID: UInt64, image: GPU.ClientImage, width: UInt32, height: UInt32,
        contentGeneration: UInt64, content: UInt64? = nil
    ) -> Bool where GPU: GraphiteImageExchange {
        let commitInstant = telemetryClock.now
        func fail(_ stage: String) -> Bool {
            NucleusLogger(subsystem: "surface-texture").error(
                "failed stage=\(stage) id=\(clientSurfaceID) size=\(width)x\(height)")
            return false
        }
        guard clientSurfaceID != 0 else { return fail("invalid-id") }
        guard let driver = frameDriver else { return fail("missing-frame-driver") }
        // The core's owner serializes client commits, frame recording, and
        // submission. The old backing's last possible use is therefore the most
        // recent submission, not a hypothetical future frame. Retiring at
        // lastSubmittedSerial also guarantees release when replacement is the last
        // commit and no later frame is submitted.
        let retirement = ClientResourceRetirement.atMutation(
            lastSubmittedSerial: lastSubmittedSerial)
        guard
            let wrapped = unsafe gpu.importClientImage(
                image, forClientSurface: clientSurfaceID, recorder: driver.recorder,
                retiringPreviousAt: retirement.submissionSerial)
        else { return fail("gpu-import") }
        let shown = unsafe shownImage(wrapped, clientSurfaceID: clientSurfaceID)
        unsafe driver.clients.show(
            shown.image, on: clientSurfaceID, revision: contentGeneration,
            isExtendedRange: shown.extendedRange)
        dropPendingClientUpload(clientSurfaceID: clientSurfaceID)
        clientContents[clientSurfaceID] = content
        admission.noteCommit(clientSurfaceID, at: commitInstant)
        return true
    }

    /// The content generation for a fresh client upload.
    package func freshContentGeneration() -> UInt64 { nextGeneration() }

    /// The client's own name for the content `clientSurfaceID`'s texture
    /// holds, when its client named it.
    package func clientContent(clientSurfaceID: UInt64) -> UInt64? {
        clientContents[clientSurfaceID]
    }

    // MARK: - Uploads the GPU owner transfers

    /// Storage of `byteCount` bytes for a client image, which a writer
    /// outside the renderer fills before `registerClientUpload` takes it, or
    /// nil when the GPU owner stages none.
    package func makeClientStaging(byteCount: Int) -> (any ClientStaging)?
    where GPU: ClientUploadQueue {
        gpu.makeClientStaging(byteCount: byteCount)
    }

    /// Display `upload` as the content of `clientSurfaceID` from the next frame.
    /// The transfer waits for that frame, outside Wayland dispatch; a newer
    /// upload for the surface replaces one still waiting, and transfers the
    /// rows of both. The upload's receipt says what became of it. `content`
    /// is the client's own name for the image, which a frame's contributions
    /// report once its transfer is submitted.
    @discardableResult
    package func registerClientUpload(
        clientSurfaceID: UInt64, upload: ClientUpload, content: UInt64? = nil
    ) -> Bool where GPU: ClientUploadQueue & GraphiteImageExchange {
        let commitInstant = telemetryClock.now
        guard clientSurfaceID != 0, frameDriver != nil else {
            upload.receipt.resolve(.refused)
            return false
        }
        var upload = upload
        if let replaced = pendingClientUploads[clientSurfaceID] {
            upload = upload.replacing(replaced.upload)
            clientUploadStats.coalesced &+= 1
            clientUploadStats.pendingBytes &-= replaced.upload.transferBytes
        }
        pendingClientUploads[clientSurfaceID] = PendingClientUpload(
            upload: upload, generation: nextGeneration(), content: content)
        clientUploadStats.enqueued &+= 1
        if Trace.enabled {
            Trace.plot("swift.renderer.transfer.enqueued_bytes", upload.transferBytes)
        }
        clientUploadStats.pendingBytes &+= upload.transferBytes
        admission.noteCommit(clientSurfaceID, at: commitInstant)
        return true
    }

    /// Transfer the waiting uploads of `clientSurfaceIDs` into their
    /// textures in one submission, ahead of the drawing that samples them, and
    /// show those textures. Every other upload keeps waiting for a frame that
    /// draws its surface, so none delays a frame that does not.
    ///
    /// Returns false when the queue refused the transfers, which then wait for
    /// the next frame while every surface shows what it did. An upload that is
    /// refused itself does not hold up the frame.
    ///
    /// A submitted transfer stands whatever becomes of the frame after it, so
    /// the surfaces show their new content from here on.
    func submitPendingClientUploads(for clientSurfaceIDs: [UInt64]) -> Bool {
        guard let driver = frameDriver,
            clientSurfaceIDs.contains(where: { pendingClientUploads[$0] != nil })
        else { return true }
        let stage = Trace.beginZone("renderer.client_upload_batch")
        defer { stage.end() }
        // Only registerClientUpload can populate this queue.
        guard let transfers = gpu as? any ClientUploadQueue & GraphiteImageExchange else {
            preconditionFailure("Pending uploads require a transfer queue")
        }
        var uploads: [(id: UInt64, pending: PendingClientUpload)] = []
        for id in clientSurfaceIDs {
            guard let pending = pendingClientUploads.removeValue(forKey: id) else { continue }
            uploads.append((id, pending))
        }
        // The previous content's last possible use is the most recent
        // submission, as for a GPU import.
        let retirement = ClientResourceRetirement.atMutation(
            lastSubmittedSerial: lastSubmittedSerial)
        var staged: [StagedClientUpload] = []
        for (id, pending) in uploads {
            clientUploadStats.pendingBytes &-= pending.upload.transferBytes
            guard
                let image = unsafe transfers.stageClientUpload(
                    pending.upload, forClientSurface: id, recorder: driver.recorder,
                    retiringPreviousAt: retirement.submissionSerial)
            else {
                pending.upload.receipt.resolve(.refused)
                clientUploadStats.failed &+= 1
                continue
            }
            unsafe staged.append(
                StagedClientUpload(clientSurfaceID: id, pending: pending, image: image))
        }
        guard !staged.isEmpty else { return true }
        var measure: ((UInt64?) -> Void)?
        if Trace.enabled {
            // The first image's sequence identifies this batch even when
            // several images share a single submission.
            let batch = clientUploadStats.uploaded &+ 1
            Trace.plot("swift.renderer.transfer.batch", batch)
            Trace.plot(
                "swift.renderer.transfer.bytes",
                staged.reduce(UInt64(0)) { $0 &+ $1.pending.upload.transferBytes })
            measure = { elapsed in
                let zone = Trace.beginZone("renderer.transfer_complete")
                Trace.plot("swift.renderer.transfer.completed", batch)
                if let elapsed { Trace.plot("swift.renderer.transfer.gpu_ns", elapsed) }
                zone.end()
            }
        }
        guard transfers.submitClientUploads(measure: measure) else {
            // Nothing reached the queue. The uploads wait for the next frame.
            for entry in staged {
                pendingClientUploads[entry.clientSurfaceID] = entry.pending
                clientUploadStats.pendingBytes &+= entry.pending.upload.transferBytes
                clientUploadStats.failed &+= 1
            }
            // No frame is submitted after this to notice.
            if gpu.isDeviceLost { loseDevice() }
            return false
        }
        for entry in staged {
            let id = entry.clientSurfaceID
            let upload = entry.pending.upload
            upload.receipt.resolve(.accepted)
            // A surface switching from a GPU import stops displaying it with
            // this submission.
            transfers.retireClientImage(forClientSurface: id, at: retirement.submissionSerial)
            let shown = unsafe shownImage(entry.image, clientSurfaceID: id)
            unsafe driver.clients.show(
                shown.image, on: id, revision: entry.pending.generation,
                isExtendedRange: shown.extendedRange)
            clientContents[id] = entry.pending.content
            clientUploadStats.stagedBytes &+= upload.transferBytes
            clientUploadStats.uploaded &+= 1
        }
        return true
    }

    /// Forget `clientSurfaceID`'s waiting upload: the surface is gone or shows
    /// other content.
    private func dropPendingClientUpload(clientSurfaceID: UInt64) {
        guard let pending = pendingClientUploads.removeValue(forKey: clientSurfaceID) else {
            return
        }
        pending.upload.receipt.resolve(.refused)
        clientUploadStats.pendingBytes &-= pending.upload.transferBytes
    }

    /// Drop a client surface's imported texture (surface destroyed / content
    /// detached), and retire the GPU import.
    package func releaseSurfaceTexture(clientSurfaceID: UInt64) where GPU: GraphiteImageExchange {
        admission.noteCommit(clientSurfaceID, at: nil)
        clientColors[clientSurfaceID] = nil
        evictClientSurfaceContent(clientSurfaceID: clientSurfaceID)
    }

    /// Let go of the content the core holds for `clientSurfaceID`, which it
    /// may be given again later, and keep how the surface's buffers are read.
    /// Its texture and import retire at the last submission that may sample
    /// them, and a waiting upload is refused.
    package func evictClientSurfaceContent(clientSurfaceID: UInt64)
    where GPU: GraphiteImageExchange {
        clientContents[clientSurfaceID] = nil
        frameDriver?.clients.release(clientSurfaceID)
        dropPendingClientUpload(clientSurfaceID: clientSurfaceID)
        gpu.releaseClientSurface(
            clientSurfaceID,
            at: ClientResourceRetirement.atMutation(
                lastSubmittedSerial: lastSubmittedSerial
            ).submissionSerial)
    }

    /// Read `clientSurfaceID`'s buffers as `color` says; nil reads them as
    /// the working space. Applies to the buffer it shows now and every later
    /// one. Returns false, reading them in sRGB, when the renderer cannot
    /// convert from its space.
    @discardableResult
    package func setClientSurfaceColor(clientSurfaceID: UInt64, _ color: SurfaceColor?) -> Bool {
        var wanted = color ?? .sRGB
        let shown = clientSurfaceColor(clientSurfaceID)
        guard shown.space != wanted.space || shown.alpha != wanted.alpha else {
            clientColors[clientSurfaceID]?.color = wanted
            return true
        }
        var read = ClientSurfaceColor(wanted)
        let converted = read != nil
        if !converted {
            wanted = SurfaceColor(space: .sRGB, alpha: wanted.alpha)
            read = ClientSurfaceColor(wanted)
        }
        guard let read else { return false }
        clientColors[clientSurfaceID] =
            wanted.space.isSRGB && wanted.alpha == .premultiplied ? nil : read
        guard let clients = frameDriver?.clients,
            let current = unsafe clients.image(of: clientSurfaceID)
        else { return converted }
        let image = unsafe read.reading(current)
        guard unsafe image.isValid() else { return converted }
        unsafe clients.show(
            image, on: clientSurfaceID, revision: nextGeneration(),
            isExtendedRange: !wanted.space.isSRGB)
        return converted
    }

    /// `image` as `clientSurfaceID`'s client declared its colors, and whether
    /// sampling it yields colors beyond sRGB.
    func shownImage(_ image: nucleus.skia.Image, clientSurfaceID: UInt64)
        -> (image: nucleus.skia.Image, extendedRange: Bool)
    {
        guard let color = clientColors[clientSurfaceID] else {
            return unsafe (image, image.isExtendedRange())
        }
        let read = unsafe color.reading(image)
        guard unsafe read.isValid() else { return unsafe (image, image.isExtendedRange()) }
        return unsafe (read, !color.color.space.isSRGB || image.isExtendedRange())
    }
}

/// A client surface's declared colors, the Skia space it samples in, and how a
/// composer's shaders read it.
@safe struct ClientSurfaceColor {
    var color: SurfaceColor
    let skia: nucleus.skia.ColorSpace
    let decoding: ColorDecoding

    /// Nil when the renderer cannot convert from its space.
    init?(_ color: SurfaceColor) {
        // An output's own description names its whole profile, and a client may
        // declare that one.
        guard let skia = color.space.skiaColorSpace(),
            let space = color.space.preparedForRendering(),
            let decoding = ColorDecoding(SurfaceColor(space: space, alpha: color.alpha))
        else { return nil }
        self.color = color
        self.skia = skia
        self.decoding = decoding
    }

    /// How a composer reads an image of these colors, whose alpha counts as one
    /// if it `isOpaque`; nil where they are the working space's.
    func decoding(isOpaque: Bool) -> ColorDecoding? {
        ColorDecoding.isNeeded(for: color, isOpaque: isOpaque) ? decoding : nil
    }

    /// `image`'s pixels as these colors.
    func reading(_ image: nucleus.skia.Image) -> nucleus.skia.Image {
        let alpha: nucleus.skia.ImageAlpha =
            switch color.alpha {
            case .premultiplied: .premultiplied
            case .premultipliedLight: .premultipliedLight
            case .straight: .straight
            }
        return unsafe image.withColorSpace(skia).withAlpha(alpha)
    }
}
