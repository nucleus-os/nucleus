import NucleusDrm
import Glibc
package import NucleusCompositorRendererLinux
package import NucleusCompositorServer
internal import NucleusRenderer
internal import NucleusRendererVulkan

extension DrmSyncobjTimeline: RenderSyncobjTimeline {}

extension CompositorRenderer: CompositorRenderService {
    package func importSyncobjTimeline(fd: Int32) -> (any RenderSyncobjTimeline)? {
        syncobjTimeline(importing: fd)
    }

    package func holdsRelease(_ release: RenderSyncPoint) -> Bool {
        guard let timeline = release.timeline as? DrmSyncobjTimeline else { return false }
        return holdsRelease(DrmSyncPoint(timeline: timeline, point: release.point))
    }

    package func importShm(
        previousIOSurfaceID: UInt32,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        stride: UInt32,
        pixels: Span<UInt8>
    ) -> UInt32 {
        let id =
            previousIOSurfaceID != 0
            ? previousIOSurfaceID
            : allocSurfaceId()
        return registerSurfaceShm(
            iosurfaceID: UInt64(id),
            pixels: pixels,
            width: width,
            height: height,
            drmFormat: drmFormat,
            stride: stride
        ) ? id : 0
    }

    package func importDmabuf(_ request: RenderDmabufImport) -> UInt32 {
        guard let firstPlane = request.planes.first else { return 0 }
        // Every timeline a client names was imported by this renderer.
        func syncPoint(_ point: RenderSyncPoint?) -> DrmSyncPoint?? {
            guard let point else { return .some(nil) }
            guard let timeline = point.timeline as? DrmSyncobjTimeline else { return nil }
            return DrmSyncPoint(timeline: timeline, point: point.point)
        }
        guard let acquire = syncPoint(request.acquire), let release = syncPoint(request.release)
        else { return 0 }
        let id =
            request.previousIOSurfaceID != 0
            ? request.previousIOSurfaceID
            : allocSurfaceId()
        let planes = request.planes.map {
            DmaBufPlane(
                fd: $0.fd,
                offset: UInt64($0.offset),
                rowPitch: UInt64($0.stride))
        }
        return registerSurfaceDmabuf(
            ImportedClientBuffer(
                iosurfaceID: UInt64(id),
                fd: firstPlane.fd,
                width: request.width,
                height: request.height,
                drmFormat: request.drmFormat,
                modifier: request.modifier,
                planes: planes),
            acquire: acquire,
            release: release
        ) ? id : 0
    }

    package func releaseIOSurface(_ id: UInt32) {
        guard id != 0 else { return }
        releaseSurfaceTexture(iosurfaceID: UInt64(id))
    }

    package func dmabufFormats() -> [RenderDmabufFormat] {
        dmabufSupportedFormats().map {
            RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
        }
    }

    package func dmabufScanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche? {
        guard let scanout = presenter?.scanoutFormats(outputID: outputID) else { return nil }
        return RenderDmabufScanoutTranche(
            device: scanout.device,
            formats: scanout.formats.map {
                RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
            })
    }

    package func probeDmabuf(_ request: RenderDmabufProbe) -> Bool {
        guard let firstPlane = request.planes.first else { return false }
        return canImportSurfaceDmabuf(
            fd: firstPlane.fd,
            width: request.width,
            height: request.height,
            drmFormat: request.drmFormat,
            modifier: request.modifier,
            planes: request.planes.map {
                DmaBufPlane(
                    fd: $0.fd,
                    offset: UInt64($0.offset),
                    rowPitch: UInt64($0.stride))
            })
    }

    package var presentationClockID: UInt32 {
        presenter?.presentationClockID ?? UInt32(CLOCK_MONOTONIC)
    }

    package func gammaRampSize(outputID: UInt64) -> UInt32 {
        presenter?.gammaRampSize(outputID: outputID) ?? 0
    }

    package func clearGamma(outputID: UInt64) {
        presenter?.clearGamma(outputID: outputID)
    }

    package func forcePresent(outputID: UInt64) {
        presenter?.forcePresent(outputID: outputID)
    }

    package func applyGamma(_ ramp: RenderGammaRamp) -> Bool {
        presenter?.applyGamma(
            outputID: ramp.outputID,
            red: ramp.red,
            green: ramp.green,
            blue: ramp.blue) ?? false
    }

    package func beginCaptureOutput(
        outputID: UInt64,
        sourceRegion: RenderCaptureRegion?,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64? {
        beginCaptureOutputBGRA(
            outputID: outputID,
            sourceX: sourceRegion?.x ?? 0,
            sourceY: sourceRegion?.y ?? 0,
            sourceWidth: sourceRegion?.width ?? 0,
            sourceHeight: sourceRegion?.height ?? 0
        ) { capture in
            completion(
                capture.map {
                    RenderPixelCapture(
                        pixels: $0.pixels,
                        width: $0.width,
                        height: $0.height,
                        originX: $0.originX,
                        originY: $0.originY)
                })
        }
    }

    package func beginReadSurface(
        iosurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64? {
        beginReadSurfaceTextureBGRA(iosurfaceID: iosurfaceID) { capture in
            completion(
                capture.map {
                    RenderPixelCapture(
                        pixels: $0.pixels,
                        width: $0.width,
                        height: $0.height,
                        originX: $0.originX,
                        originY: $0.originY)
                })
        }
    }

    package func captureSurfaceSnapshot(
        iosurfaceID: UInt32
    ) -> RenderSnapshot? {
        guard
            let capture = captureSurfaceSnapshot(
                iosurfaceID: UInt64(iosurfaceID))
        else { return nil }
        return RenderSnapshot(
            handle: capture.handle,
            width: capture.width,
            height: capture.height,
            release: { [self] in releaseSnapshot($0) })
    }

    package func beginCaptureOutput(
        to request: RenderDmabufCapture,
        completion: @escaping @MainActor (Bool) -> Void
    ) -> UInt64? {
        guard let firstPlane = request.planes.first else { return nil }
        let region = request.sourceRegion
        return beginCaptureOutputToDmabuf(
            outputID: request.outputID,
            fd: firstPlane.fd,
            width: request.width,
            height: request.height,
            drmFormat: request.drmFormat,
            modifier: request.modifier,
            planes: request.planes.map {
                DmaBufPlane(
                    fd: $0.fd,
                    offset: UInt64($0.offset),
                    rowPitch: UInt64($0.stride))
            },
            sourceX: region?.x ?? 0,
            sourceY: region?.y ?? 0,
            sourceWidth: region?.width ?? 0,
            sourceHeight: region?.height ?? 0,
            overlayCursor: request.overlaysCursor,
            completion: completion)
    }
}
