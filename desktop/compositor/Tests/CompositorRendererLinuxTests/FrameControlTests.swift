internal import DmaBufLayout
import Drm
import Glibc
import NucleusGraphics
internal import NucleusRendering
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
    @Test func gpuDRM_frameControls() throws {
        let (presenter, output) = try virtualDisplay()
        let renderer = presenter.renderer
        let paints = renderer.store.resourceHost.paintContents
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
        let imported = ImportedClientBuffer(
            identity: buffer, clientSurfaceID: 42, fd: buffer.keptDmaBufFd,
            width: UInt32(side), height: UInt32(side), drmFormat: buffer.drmFormat,
            modifier: buffer.modifier,
            planes: buffer.planes.map {
                DmaBufPlane(offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
            },
            content: 1)
        let timeline = try requireValue(
            DrmSyncobjTimeline(creatingOn: client.drm), "no client timeline")
        var flipped: UInt64?
        var fences: CompositeFenceTelemetry?
        var flip: UInt64 = 0
        presenter.onOutputPresented = { _, _, _, frame, timestamp, _, _, sample in
            flipped = frame
            fences = sample
            flip = timestamp
        }
        print("frame controls mode=\(output.preferredMode)")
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
                let fill = nucleus.skia.Color(r: color.r, g: color.g, b: color.b, a: 1)
                let signal = try ExternalImageDmaBufTests().paint(
                    buffer, width: Int32(side), height: Int32(side), color: fill,
                    blends: blends, core: client.core)
                ready = signal
                let point = DrmSyncPoint(timeline: timeline, point: 1)
                try requireTrue(point.importSyncFile(signal.syncFd), "no acquire fence")
                try requireTrue(
                    renderer.registerSurfaceDmabuf(
                        imported, attachment: ClientAttachment(retired: {}), acquire: point),
                    "client import failed")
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
                    update.contentDamage = RenderRect(x: 0, y: 0, w: 32, h: 32)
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
            guard case .success = renderer.store.ingest(transaction) else {
                throw VulkanLaneTestFailure.requirement("rejected \(control) scene")
            }
            var captured: WritebackFrame??
            fences = nil
            try requireTrue(
                presenter.captureNextScannedOutFrame(outputID: output.id) { captured = .some($0) },
                "no writeback")
            let start = rendererMonotonicNowNs()
            let result = presenter.renderOutput(output.id)
            #expect(result.outcome == .submitted)
            let frame = try requireValue(result.telemetry, "no composition for \(control)")
            let accepted = try requireValue(result.accepted, "no acceptance for \(control)")
            #expect(accepted.frameSerial == frame.frameSerial)
            if control == .acquire {
                #expect(accepted.contributions.map(\.content) == [1])
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while (captured == nil || fences == nil), ContinuousClock.now < deadline {
                presenter.handleDrmEvents()
                usleep(1_000)
            }
            let sample = try requireValue(fences, "no flip for \(control)")
            #expect(flipped == accepted.frameSerial)
            let image = try requireValue(captured ?? nil, "no writeback for \(control)")
            #expect(image.rgb(x: 0, y: 0) == (control == .full ? 0xFF0000 : rgb))
            #expect(image.rgb(x: 31, y: 31) == (control == .full ? 0xFF0000 : rgb))
            #expect(image.rgb(x: 32, y: 32) == rgb)
            #expect(image.rgb(x: 100, y: 100) == rgb)
            #expect(sample.clientAcquireFenceCount == (control == .acquire ? 1 : 0))
            #expect(frame.paintRepaintCount == (control == .acquire ? 0 : 1))
            if control == .sparse { #expect(frame.damagePixelCount == 32 * 32) }
            if control == .full { #expect(frame.fullDamage) }
            if let acquire = sample.latestClientAcquireSignalNs, let ready = sample.renderCompleteNs
            {
                #expect(acquire <= ready)
            }
            print(
                "control=\(control) serial=\(frame.frameSerial) start=\(start)"
                    + " accepted=\(accepted.acceptedNs)"
                    + " flip=\(flip) damage=\(frame.damagePixelCount)"
                    + " resolve=\(frame.timings.resolveNs) pipelines=\(frame.compiledPipelines)"
                    + " acquire=\(sample.latestClientAcquireSignalNs.map(String.init) ?? "NULL")"
                    + " gpu=\(sample.gpuElapsedNs.map(String.init) ?? "NULL")"
                    + " ready=\(sample.renderCompleteNs.map(String.init) ?? "NULL")")
        }
        renderer.releaseSurfaceTexture(clientSurfaceID: 42)
        #expect(presenter.prepareShutdown() == .complete)
    }
}
