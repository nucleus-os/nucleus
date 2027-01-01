internal import DmaBufLayout
import Drm
import Glibc
import BitmeadowGraphics
internal import BitmeadowRendering
import RenderModel
import SkiaGraphiteBridge
import Testing
import WindowClientRender

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

extension VirtualDisplayTests {
    /// Keep the displayed color independent of overdraw. Move the expensive
    /// blends across the acquire boundary by recording on a second device.
    @Test func gpuDRM_frameControls() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let paints = store.resourceHost.paintContents
        let side: Float = 2048
        let client = try ExternalImageDmaBufTests.NodeCore(applicationName: "FrameControls")
        let images = WindowClientExternalImages(
            core: client.core, renderDevice: client.renderDevice)
        let buffer = try requireValue(
            ScanoutBuffer.allocate(
                gbm: client.gbm, drmFormat: DrmFourcc.argb8888,
                width: UInt32(side), height: UInt32(side),
                modifiers: client.renderableAdvertisedModifiers(images), usage: .renderableOnly,
                device: client.core.gpu.device, keepDmaBufFdForKms: true),
            "could not allocate the client image")
        defer {
            client.core.waitForGpuIdle()
            withExtendedLifetime((client, buffer)) {}
        }
        // Attach the client's image, or what is left of it without its planes,
        // and say whether the renderer refused it at once and which content
        // the surface has then.
        func register(
            broken: Bool = false, retired: @escaping @Sendable () -> Void = {},
            acquireFence: SyncFile?
        ) async throws -> (refused: Bool, content: UInt64?) {
            let refusals = ReleaseLog()
            return try await presenter.onRenderer { frames in
                let planes = buffer.planes.map {
                    DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                }
                frames.renderer.registerSurfaceDmabuf(
                    ImportedClientBuffer(
                        identity: buffer, client: 1, clientSurfaceID: 42,
                        fd: buffer.keptDmaBufFd,
                        width: buffer.width, height: buffer.height, drmFormat: buffer.drmFormat,
                        modifier: buffer.modifier, planes: broken ? [] : planes, content: 1),
                    attachment: ClientAttachment(
                        refused: refusals.handler("refused"), retired: retired),
                    acquireFence: acquireFence?.fileDescriptor)
                return (
                    !refusals.released.isEmpty,
                    frames.renderer.core.clientContent(clientSurfaceID: 42)
                )
            }
        }
        var flipped: (flip: ScanoutFlip, cost: CompositionCost?)?
        let report: @MainActor (ScanoutFlip, CompositionCost?) -> Void = { flipped = ($0, $1) }
        // The renderer tells a frame's cost once, to the first who asks.
        try requireValue(presenter.displays[0], "the virtual display is not open").display.post {
            [answers, renderer = presenter.renderer(at: 0).owner] device in
            device.report = { [goOn = device.report] said in
                if case .flipped(let flip) = said {
                    renderer.post { frames in
                        let cost = frames.noteFlipped(flip)
                        answers.add { report(flip, cost) }
                    }
                }
                goOn(said)
            }
        }
        // The initial insertion is structural. Local damage requires both
        // snapshots to be free of structural changes.
        enum Control: CaseIterable {
            case warm, baseline, full, sparse, producer, gpu, acquire, recovery
        }
        for control in Control.allCases {
            let blue = control == .warm || control == .producer || control == .acquire
            let color = blue ? Color(0, 0, 1, 1) : Color(0, 1, 0, 1)
            let rgb: UInt32 = blue ? 0x0000FF : 0x00FF00
            var transaction = Transaction(contextId: compositorContextId)
            var paint: PaintContentHandle?
            defer { if let paint { paints.release(paint) } }
            var ready: DrmRenderSync?
            defer { withExtendedLifetime(ready) {} }
            let blends = 3_072
            let count = control == .producer ? 50_000 : (control == .gpu ? blends : 1)
            var update = LayerPropertyUpdate(nodeId: 1)
            if control == .acquire {
                let fill = bitmeadow.skia.Color(r: color.r, g: color.g, b: color.b, a: 1)
                let signal = try ExternalImageDmaBufTests().paint(
                    buffer, width: Int32(side), height: Int32(side), color: fill,
                    blends: blends, core: client.core)
                ready = signal
                // No frame drew the surface yet: the one that does imports
                // the buffer.
                let attached = try await register(acquireFence: signal.fence)
                try requireTrue(!attached.refused, "client import failed")
                #expect(attached.content == nil)
                update.content = .external(ClientSurfaceID(raw: 42))
            } else {
                let base = PaintCommand(
                    kind: .rect, x: 0, y: 0, w: side, h: side, color: color)
                let size: Float = control == .gpu ? side : (control == .producer ? 1 : 32)
                let blend = PaintCommand(
                    kind: .rect, x: 0, y: 0, w: size, h: size,
                    color: control == .full
                        ? Color(1, 0, 0, 1) : Color(color.r, color.g, color.b, 0.5))
                let handle = paints.register(
                    [base] + Array(repeating: blend, count: count), width: side, height: side)
                paint = handle
                update.content = .paint(handle)
                if control == .sparse {
                    update.contentDamage = [RenderRect(x: 0, y: 0, w: 32, h: 32)]
                }
            }
            if control == .warm {
                var layer = LayerCreated(
                    nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                    anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: side, h: side))
                layer.initialContent = .paint(try #require(paint))
                transaction.created = [layer]
                transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
            } else {
                transaction.propertyUpdates = [update]
            }
            guard case .success = store.ingest(transaction) else {
                throw VulkanLaneTestFailure.requirement("rejected \(control) scene")
            }
            var captured: WritebackFrame??
            flipped = nil
            try requireTrue(
                presenter.captureNextScannedOutFrame(outputID: output.id) {
                    captured = .some($0)
                }, "no writeback")
            let result = try show(output.id, of: store, on: presenter)
            #expect(result.outcome == .submitted)
            let frame = try requireValue(result.telemetry, "no composition for \(control)")
            let accepted = try requireValue(result.accepted, "no acceptance for \(control)")
            #expect(accepted.frameSerial == frame.frameSerial)
            if control == .acquire {
                #expect(accepted.contributions.map(\.content) == [1])
            }
            serve { captured != nil && flipped != nil }
            let (flip, sampled) = try requireValue(flipped, "no flip for \(control)")
            let cost = try requireValue(sampled, "no cost for \(control)")
            #expect(flip.frameSerial == accepted.frameSerial)
            #expect(flip.submissionID == accepted.submissionID)
            #expect(flip.acceptedNs == accepted.acceptedNs)
            #expect(flip.offeredNs <= flip.acceptedNs)
            #expect(flip.readyNs >= flip.offeredNs)
            let image = try requireValue(captured ?? nil, "no writeback for \(control)")
            #expect(image.rgb(x: 0, y: 0) == (control == .full ? 0xFF0000 : rgb))
            #expect(image.rgb(x: 31, y: 31) == (control == .full ? 0xFF0000 : rgb))
            #expect(image.rgb(x: 32, y: 32) == rgb)
            #expect(image.rgb(x: 100, y: 100) == rgb)
            #expect(cost.clientAcquireCount == (control == .acquire ? 1 : 0))
            // Only a painting of many commands takes a texture.
            #expect(
                frame.paintRepaintCount == (control == .producer || control == .gpu ? 1 : 0))
            #expect(
                frame.paintInPlaceCount + frame.paintRepaintCount == (control == .acquire ? 0 : 1))
            // The damage, and the pixel beyond it that antialiasing can reach.
            if control == .sparse { #expect(frame.damagePixelCount == 33 * 33) }
            if control == .full { #expect(frame.fullDamage) }
            if let acquired = cost.latestClientAcquireNs, let drawn = flip.renderCompleteNs {
                #expect(acquired <= drawn)
            }
        }
        // A buffer the renderer cannot import leaves the surface blank, not on
        // what it showed.
        var shown = LayerPropertyUpdate(nodeId: 1)
        shown.content = .external(ClientSurfaceID(raw: 42))
        var showing = Transaction(contextId: compositorContextId)
        showing.propertyUpdates = [shown]
        guard case .success = store.ingest(showing) else {
            throw VulkanLaneTestFailure.requirement("rejected the client's scene")
        }
        #expect(try show(output.id, of: store, on: presenter).outcome == .submitted)
        let log = ReleaseLog()
        let refused = try await register(
            broken: true, retired: log.handler("broken"), acquireFence: nil)
        #expect(refused.refused)
        #expect(refused.content == nil)
        #expect(log.released == ["broken"])
        await shutDown(presenter)
    }
}
