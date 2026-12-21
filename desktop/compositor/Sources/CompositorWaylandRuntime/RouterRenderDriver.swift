// The render/DRM execution driver. Router protocol delegates call the Swift
// server's typed render service, set what its displays show, and answer what
// the render device and the displays' planes can do. `RenderBridge` retains
// only compositor-owned redraw and output-intersection policy.
//
// Libwayland request entry is isolated by the generated dispatch boundary; these
// delegate conformances therefore remain typed and main-actor-isolated throughout.

import CompositorServer
import Glibc
internal import CompositorServer
import CompositorServerTypes
import LinuxPrimitives
import NucleusGraphics
import RenderModel
import WaylandServer
import WaylandServerDispatch

@MainActor
final class RouterRenderDriver {
    let server: NucleusCompositorServer
    let frameCopies: FrameCopyScheduler
    /// Finds the surfaces whose buffers the render devices read.
    weak var compositor: WlCompositor?
    /// Says which windows move.
    weak var feeder: SceneFeeder?

    init(server: NucleusCompositorServer, frameCopies: FrameCopyScheduler) {
        self.server = server
        self.frameCopies = frameCopies
    }
}

extension RouterRenderDriver: GammaControlDelegate {
    /// The renderer's final pass applies ramps, so every output takes one once
    /// there is a renderer.
    func takesGammaRamp(_ output: WlOutput) -> Bool {
        !server.renderDevices.isEmpty && server.layout.display(id: output.outputId) != nil
    }

    func setGammaRamp(_ ramp: OutputGammaRamp?, on output: WlOutput) {
        server.layout.display(id: output.outputId)?.setGammaRamp(ramp)
    }
}

// zwp_linux_dmabuf: accept a buffer in any layout some GPU samples, and point
// each surface's client at the GPUs of the outputs that show it. Creation asks
// the renderers to try the real Vulkan import path; commit-time import still
// handles device loss and allocation failure.
extension RouterRenderDriver: DmabufDelegate {
    func dmabufSupportedFormats() -> [DmabufFormat] {
        var formats: [DmabufFormat] = []
        var seen: Set<DmabufFormat> = []
        for device in server.renderDevices {
            for sampled in device.sampledFormats {
                let format = DmabufFormat(format: sampled.format, modifier: sampled.modifier)
                if seen.insert(format).inserted { formats.append(format) }
            }
        }
        return formats
    }

    /// A surface's buffers are read by the GPUs of the outputs that show it,
    /// the GPU of the one that shows most of it first; before it shows, by
    /// the GPU of the output it will show on. While its window moves it keeps
    /// the GPUs it was given, as long as each still renders, so a window that
    /// crosses another GPU's output in motion keeps its client's pool.
    func dmabufReaders(surfaceObjectID: UInt32?, current: [UInt64]) -> [DmabufTranche] {
        let devices = server.renderDevices
        guard !devices.isEmpty else { return [] }
        func tranche(_ device: RenderDeviceFacts) -> DmabufTranche {
            DmabufTranche(
                device: device.mainDevice,
                formats: device.sampledFormats.map {
                    DmabufFormat(format: $0.format, modifier: $0.modifier)
                })
        }
        let primaryOutput = server.layout.primaryDisplayID()
        guard let surfaceObjectID, let compositor,
            let surface = compositor.surface(id: surfaceObjectID)
        else {
            return server.renderDevice(drawing: primaryOutput).map { [tranche($0)] } ?? []
        }

        let root = compositor.rootSurface(of: surface)
        let window = server.windows.window(bySurfaceObjectId: root.objectId)
        if !current.isEmpty, let window, feeder?.isMoving(window) == true {
            let kept = current.compactMap { device in
                devices.first { $0.mainDevice == device }
            }
            if kept.count == current.count { return kept.map(tranche) }
        }

        let outputs = surface.enteredOutputIDs
        let main: UInt64?
        if outputs.isEmpty {
            main = root.outputBeforeShown(compositor) ?? primaryOutput
        } else if let layer = root.role as? ZwlrLayerSurface, outputs.contains(layer.outputID) {
            main = layer.outputID
        } else if let lock = root.role as? ExtSessionLockSurface, outputs.contains(lock.outputID) {
            main = lock.outputID
        } else if let dominant = window?.currentOutputID, outputs.contains(dominant) {
            main = dominant
        } else {
            main = outputs.min()
        }
        // An output no renderer draws yet adds no reader.
        func drawing(_ outputID: UInt64) -> RenderDeviceFacts? {
            guard let place = server.renderService?.renderDevice(drawing: outputID),
                devices.indices.contains(place)
            else { return nil }
            return devices[place]
        }
        guard let first = main.flatMap(drawing) ?? server.renderDevice(drawing: nil) else {
            return []
        }
        var readers = [first]
        for outputID in outputs.sorted() {
            guard let device = drawing(outputID),
                !readers.contains(where: { $0.mainDevice == device.mainDevice })
            else { continue }
            readers.append(device)
        }
        return readers.map(tranche)
    }

    func dmabufScanoutTranche(outputID: UInt64) -> DmabufTranche? {
        server.displayPlanes?.scanoutTranche(outputID: outputID).map {
            DmabufTranche(
                device: $0.device,
                formats: $0.formats.map {
                    DmabufFormat(format: $0.format, modifier: $0.modifier)
                })
        }
    }

    func dmabufProbe(_ buffer: RenderDmabuf, answer: @escaping @MainActor (Bool) -> Void) {
        guard let service = server.renderService else { return answer(false) }
        service.probeDmabuf(buffer, answer: answer)
    }

    func dmabufReleased(_ buffer: RenderDmabuf) {
        server.renderService?.releaseDmabuf(buffer)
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
        withDamage: Bool,
        previous: OutputCaptureMark?,
        completion: @escaping @MainActor (ScreencopyResult) -> Void
    ) -> UInt64? {
        guard let outputId = output?.outputId, outputId != 0,
            let currentParams = RenderBridge.screencopyParams(
                server: server,
                outputId: outputId)
        else { return nil }
        // The output must still have the geometry the frame advertised.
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
        return captureOutput(
            OutputCaptureRequest(
                outputID: outputId, sourceRegion: configuration.sourceRegion,
                width: configuration.params.width, height: configuration.params.height,
                buffer: buffer, paintsCursor: overlayCursor, waitsForChange: withDamage,
                previous: previous)
        ) { result in
            guard let result else { return completion(.failed) }
            // Top-down rows, so no y_invert flag.
            let ns = result.presentationNs
            let sec = ns / 1_000_000_000
            completion(
                ScreencopyResult(
                    ok: true,
                    tvSecHi: UInt32(truncatingIfNeeded: sec >> 32),
                    tvSecLo: UInt32(truncatingIfNeeded: sec),
                    tvNsec: UInt32(truncatingIfNeeded: ns % 1_000_000_000),
                    flags: 0, mark: result.mark, damage: result.damage))
        }
    }

    func screencopyCancelCapture(_ requestID: UInt64) {
        cancelOutputCapture(requestID)
    }
}
