import Glibc
import NucleusCompositorDrmC
internal import NucleusRenderer
package import NucleusRendererVulkan

// The KMS presenter's side of client buffers: a KMS-importable reference to
// each opaque client dma-buf, kept for direct scanout, and the release of a
// buffer a plane still holds.
@MainActor
extension DRMScanoutPresenter: RendererPresenter {
    package func scanoutFormats(
        outputID: UInt64
    ) -> (device: UInt64, formats: [DmaBufFormatModifier])? {
        // An output offers its planes' layouts when a buffer can go to its
        // screen: it shows some client space as it is, or its primary plane
        // converts.
        guard let plane = primaryPlaneFormats[outputID],
            core.outputScanoutSpace(outputID) != nil
                || bindings[outputID]?.drm.colorPipelines != nil
        else { return nil }
        let formats = renderer.dmabufSupportedFormats().filter {
            plane.get($0.format)?.modifiers.contains($0.modifier) ?? false
        }
        guard !formats.isEmpty else { return nil }
        var device = stat()
        guard unsafe fstat(drmDeviceFd, &device) == 0 else { return nil }
        return (UInt64(device.st_rdev), formats)
    }

    package func clientBufferImported(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFenceFD: Int32
    ) {
        clientScanoutBuffers.removeValue(forKey: buffer.clientSurfaceID)
        guard !scanoutAllocation.crossesDevices,
            let scanoutFormat = opaqueScanoutFormat(buffer.drmFormat)
        else {
            if acquireFenceFD >= 0 { close(acquireFenceFD) }
            return
        }
        clientScanoutBuffers[buffer.clientSurfaceID] = ClientScanoutBuffer.retain(
            gemTable: gemHandleTable,
            fd: buffer.fd,
            width: buffer.width,
            height: buffer.height,
            format: scanoutFormat,
            modifier: buffer.modifier,
            planes: buffer.planes,
            attachment: attachment,
            acquireFenceFd: acquireFenceFD)
        if clientScanoutBuffers[buffer.clientSurfaceID] == nil, acquireFenceFD >= 0 {
            close(acquireFenceFD)
        }
    }

    package func clientBufferReleased(_ clientSurfaceID: UInt64) {
        clientScanoutBuffers.removeValue(forKey: clientSurfaceID)
    }

    func clientScanoutFramebuffer(
        clientSurfaceID: UInt64,
        validateWith drm: DrmOutput
    ) -> UInt32 {
        guard let buffer = clientScanoutBuffers[clientSurfaceID],
            core.gpu.hasImport(forClientSurface: clientSurfaceID, retaining: buffer.attachment)
        else { return 0 }
        let framebufferID = buffer.framebufferId()
        guard framebufferID != 0, drm.testScanoutCommit(fbId: framebufferID)
        else { return 0 }
        return framebufferID
    }
}
