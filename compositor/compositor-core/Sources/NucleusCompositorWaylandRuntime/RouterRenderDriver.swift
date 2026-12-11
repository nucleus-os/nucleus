// The render/DRM execution driver. Router protocol delegates call the Swift
// server's typed render service. `RenderBridge` retains only compositor-owned
// redraw and output-intersection policy.
//
// Libwayland request entry is isolated by the generated dispatch boundary; these
// delegate conformances therefore remain typed and main-actor-isolated throughout.

import NucleusCompositorServer
import Glibc
internal import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusLinuxPrimitives
import NucleusRenderModel
import WaylandServer
import WaylandServerC
import WaylandServerDispatch

@MainActor
final class RouterRenderDriver {
    private let server: NucleusCompositorServer
    private let frameCopies: FrameCopyScheduler

    init(server: NucleusCompositorServer, frameCopies: FrameCopyScheduler) {
        self.server = server
        self.frameCopies = frameCopies
    }
}

// wp_presentation: advertise the renderer-selected normalized clock domain.
extension RouterRenderDriver: PresentationDelegate {
    var presentationClockId: UInt32 {
        server.renderService?
            .presentationClockID ?? UInt32(CLOCK_MONOTONIC)
    }
}

extension RouterRenderDriver: GammaControlDelegate {
    func gammaRampSize(output: WlOutput?) -> UInt32 {
        let outputID = output?.outputId ?? 0
        return server.renderService?
            .gammaRampSize(outputID: outputID) ?? 0
    }

    func gammaApply(
        output: WlOutput?,
        red: [UInt16],
        green: [UInt16],
        blue: [UInt16]
    ) {
        let outputID = output?.outputId ?? 0
        if server.renderService?.applyGamma(
            RenderGammaRamp(
                outputID: outputID,
                red: red,
                green: green,
                blue: blue)) == true
        {
            RenderBridge.requestFrame(
                server: server,
                outputId: outputID,
                reason: .outputChange)
        }
    }

    func gammaClear(output: WlOutput?) {
        let outputID = output?.outputId ?? 0
        guard let renderService = server.renderService else { return }
        renderService.clearGamma(outputID: outputID)
        RenderBridge.requestFrame(
            server: server,
            outputId: outputID,
            reason: .outputChange)
    }
}

// zwp_linux_dmabuf: advertise the GPU's importable format/modifier table + the
// render-node device. Creation probes the real Vulkan import path synchronously;
// commit-time import still handles device loss and allocation failure.
extension RouterRenderDriver: DmabufDelegate {
    func dmabufSupportedFormats() -> [DmabufFormat] {
        server.renderService?
            .dmabufFormats()
            .map {
                DmabufFormat(
                    format: $0.format,
                    modifier: $0.modifier)
            } ?? []
    }

    func dmabufMainDevice() -> UInt64 {
        server.renderService?
            .dmabufMainDevice ?? 0
    }

    func dmabufScanoutTranche(outputID: UInt64) -> DmabufScanoutTranche? {
        server.renderService?.dmabufScanoutTranche(outputID: outputID).map {
            DmabufScanoutTranche(
                device: $0.device,
                formats: $0.formats.map {
                    DmabufFormat(format: $0.format, modifier: $0.modifier)
                })
        }
    }

    func dmabufImport(_ attrs: DmabufAttrs) -> Bool {
        guard let snapshot = DmabufProbeSnapshot(attrs) else { return false }
        return server.renderService?.probeDmabuf(
            RenderDmabufProbe(
                width: snapshot.width,
                height: snapshot.height,
                drmFormat: snapshot.format,
                modifier: snapshot.modifier,
                planes: snapshot.planes.map {
                    RenderDmabufPlane(
                        fd: $0.fd,
                        offset: $0.offset,
                        stride: $0.stride)
                })) ?? false
    }
}

// wp_linux_drm_syncobj: import a client timeline fd into a renderer-owned kernel
// handle. Per-commit acquire/release points latch onto the surface aux state in
// Syncobj.swift, then travel with the committed DMABUF upload to the renderer.
extension RouterRenderDriver: DrmSyncobjDelegate {
    func importSyncobjTimeline(fd: Int32) -> (any RenderSyncobjTimeline)? {
        server.renderService?.importSyncobjTimeline(fd: fd)
    }

}

extension ScreencopyResult {
    /// The capture-failed sentinel — the router sends `failed` to the client.
    static var failed: ScreencopyResult {
        .init(ok: false, tvSecHi: 0, tvSecLo: 0, tvNsec: 0, flags: 0)
    }
}

// zwlr_screencopy: advertise an output's capturable buffer, then copy the
// composited accumulator into the client's wl_buffer. The bound wl_output resolves
// to its live DRM output by the DisplayID it carries (WlOutput.outputId); the
// client buffer (shm, or the router's own DmabufBuffer) is resolved here and handed
// across as plain values, so no transport type crosses the render-service seam. A copy
// queues its target output and runs only from that output's accepted-submission
// callback, when the accumulator contains the newly produced frame.
extension RouterRenderDriver: ScreencopyDelegate {
    func screencopyConfiguration(
        output: WlOutput?, region: WlRect?
    ) -> ScreencopyConfiguration? {
        guard let output, output.outputId != 0,
            var params = RenderBridge.screencopyParams(
                server: server,
                outputId: output.outputId)
        else { return nil }
        guard let region else {
            return ScreencopyConfiguration(
                params: params, sourceRegion: nil)
        }

        // The protocol region is output-local logical geometry. Project its
        // clipped intersection into the actual pixel extent once, then retain
        // that exact source rectangle with the advertised frame parameters.
        let logical = output.logicalRect
        guard
            let projectedX = Self.projectCaptureAxis(
                origin: region.x,
                length: region.width,
                logicalExtent: logical.width,
                pixelExtent: params.width),
            let projectedY = Self.projectCaptureAxis(
                origin: region.y,
                length: region.height,
                logicalExtent: logical.height,
                pixelExtent: params.height)
        else { return nil }
        let sourceRegion = WlRect(
            x: projectedX.origin,
            y: projectedY.origin,
            width: projectedX.length,
            height: projectedY.length)
        params.width = UInt32(projectedX.length)
        params.height = UInt32(projectedY.length)
        let stride = params.width.multipliedReportingOverflow(by: 4)
        guard !stride.overflow else { return nil }
        params.stride = stride.partialValue
        return ScreencopyConfiguration(
            params: params,
            sourceRegion: sourceRegion)
    }

    static func projectCaptureAxis(
        origin: Int32,
        length: Int32,
        logicalExtent: Int32,
        pixelExtent: UInt32
    ) -> (origin: Int32, length: Int32)? {
        guard length > 0,
            logicalExtent > 0,
            let pixelExtent = Int32(exactly: pixelExtent)
        else { return nil }
        let requestedStart = Int64(origin)
        let requestedEnd = requestedStart + Int64(length)
        let logicalExtent64 = Int64(logicalExtent)
        let clippedStart = min(max(0, requestedStart), logicalExtent64)
        let clippedEnd = min(max(0, requestedEnd), logicalExtent64)
        guard clippedEnd > clippedStart else { return nil }

        let pixelExtent64 = Int64(pixelExtent)
        let startProduct = clippedStart * pixelExtent64
        let endProduct = clippedEnd * pixelExtent64
        let pixelStart = startProduct / logicalExtent64
        var pixelEnd = endProduct / logicalExtent64
        if endProduct % logicalExtent64 != 0 { pixelEnd += 1 }
        guard pixelEnd > pixelStart,
            let projectedStart = Int32(exactly: pixelStart),
            let projectedLength = Int32(exactly: pixelEnd - pixelStart)
        else { return nil }
        return (projectedStart, projectedLength)
    }

    func screencopyCapture(
        output: WlOutput?, configuration: ScreencopyConfiguration,
        overlayCursor: Bool,
        buffer: WaylandResourceReference<WlBufferServer>,
        withDamage _: Bool,
        completion: @escaping @MainActor (ScreencopyResult) -> Void
    ) -> UInt64? {
        guard let id = output?.outputId, id != 0 else { return nil }
        return captureImpl(
            outputId: id, configuration: configuration,
            overlayCursor: overlayCursor,
            buffer: buffer,
            completion: completion)
    }

    func screencopyCancelCapture(_ requestID: UInt64) {
        frameCopies.cancel(requestID)
    }

    /// Copy the output's next frame into the client's wl_buffer: a DMA-BUF in
    /// the frame's own GPU submission, or `wl_shm` from the GPU's readback on
    /// the main actor, under libwayland's access guard. A nil region copies
    /// the whole output.
    private func captureImpl(
        outputId: UInt64,
        configuration: ScreencopyConfiguration,
        overlayCursor: Bool,
        buffer: WaylandResourceReference<WlBufferServer>,
        completion: @escaping @MainActor (ScreencopyResult) -> Void
    ) -> UInt64? {
        guard buffer.isLive,
            let currentParams = RenderBridge.screencopyParams(
                server: server,
                outputId: outputId)
        else { return nil }
        if let source = configuration.sourceRegion {
            let endX = Int64(source.x) + Int64(source.width)
            let endY = Int64(source.y) + Int64(source.height)
            guard source.x >= 0,
                source.y >= 0,
                source.width > 0,
                source.height > 0,
                UInt32(source.width) == configuration.params.width,
                UInt32(source.height) == configuration.params.height,
                endX <= Int64(currentParams.width),
                endY <= Int64(currentParams.height)
            else { return nil }
        } else {
            guard currentParams.width == configuration.params.width,
                currentParams.height == configuration.params.height
            else { return nil }
        }
        let sourceRegion = configuration.sourceRegion.map {
            RenderCaptureRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        let cursor = overlayCursor ? Self.cursor(server: server, outputId: outputId) : nil
        let width = configuration.params.width
        let height = configuration.params.height
        if let dmabuf = buffer.retainedSemanticOwner(as: DmabufBuffer.self) {
            guard !dmabuf.attrs.planes.isEmpty else { return nil }
            return frameCopies.copy(
                RenderFrameCopy(
                    outputID: outputId, sourceRegion: sourceRegion, width: width,
                    height: height,
                    destination: .dmabuf(Self.renderDmabufDestination(dmabuf.attrs)),
                    cursor: cursor)
            ) { delivered in
                completion(delivered.map(Self.captureResult) ?? .failed)
            }
        }
        guard buffer.shmMetadata != nil else { return nil }
        return frameCopies.copy(
            RenderFrameCopy(
                outputID: outputId, sourceRegion: sourceRegion, width: width, height: height,
                destination: .pixels, cursor: cursor)
        ) { delivered in
            guard let delivered, let pixels = delivered.pixels,
                Self.write(pixels, toShmResource: buffer)
            else { return completion(.failed) }
            completion(Self.captureResult(delivered))
        }
    }

    /// Write a copy's rows into a `wl_shm` buffer of the same size.
    private static func write(
        _ pixels: any RenderFrameCopyPixels,
        toShmResource buffer: WaylandResourceReference<WlBufferServer>
    ) -> Bool {
        (try? buffer.withMutableShmBytes { metadata, destination in
            guard metadata.width == pixels.width, metadata.height == pixels.height else {
                return false
            }
            return unsafe destination.withUnsafeMutableBytes { bytes in
                unsafe pixels.copy(into: bytes, stride: metadata.stride)
            }
        }) ?? false
    }

    /// A client DMA-BUF as a frame copy's destination, planes in order.
    static func renderDmabufDestination(_ attrs: DmabufAttrs) -> RenderDmabufDestination {
        RenderDmabufDestination(
            drmFormat: attrs.format,
            modifier: attrs.modifier,
            planes: attrs.planes.map { plane in
                plane.withBorrowedDescriptor {
                    RenderDmabufPlane(fd: $0.rawValue, offset: plane.offset, stride: plane.stride)
                }
            })
    }

    /// The cursor as `outputId` shows it, in output pixels; nil when it has
    /// no image or the output is unknown.
    private static func cursor(
        server: NucleusCompositorServer, outputId: UInt64
    ) -> RenderCaptureCursor? {
        guard let output = server.layout.display(id: outputId) else { return nil }
        let cursor = server.cursor
        let width = Int(cursor.width)
        let height = Int(cursor.height)
        guard width > 0, height > 0, cursor.pixels.count >= width * height * 4 else {
            return nil
        }
        let scale = output.fractionalScale
        let x =
            Int32(((server.events.cursorX - output.logicalRect.x) * scale).rounded())
            - Int32(cursor.hotSpotX)
        let y =
            Int32(((server.events.cursorY - output.logicalRect.y) * scale).rounded())
            - Int32(cursor.hotSpotY)
        return RenderCaptureCursor(
            pixels: Array(cursor.pixels.prefix(width * height * 4)), width: Int32(width),
            height: Int32(height), x: x, y: y)
    }

    /// A finished copy's result, stamped with the presentation that showed
    /// its frame, or the time now when that presentation had no usable time.
    /// Top-down rows, so no y_invert flag.
    private static func captureResult(_ delivered: DeliveredFrameCopy) -> ScreencopyResult {
        let ns = delivered.presentation?.presentationNs ?? LinuxMonotonicClock.nowNanoseconds()
        let sec = ns / 1_000_000_000
        return ScreencopyResult(
            ok: true,
            tvSecHi: UInt32(truncatingIfNeeded: sec >> 32),
            tvSecLo: UInt32(truncatingIfNeeded: sec),
            tvNsec: UInt32(truncatingIfNeeded: ns % 1_000_000_000),
            flags: 0)
    }
}
