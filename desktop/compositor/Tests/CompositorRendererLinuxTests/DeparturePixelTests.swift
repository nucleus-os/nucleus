import FrameExecution
import FramePlanning
import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

/// Exercise the renderer's transition from a live client to its immutable
/// snapshot. Step the root transform directly so capture never depends on
/// wall time or the spring's sampling frequency.
@MainActor
@Suite struct DeparturePixelTests {
    private func scene() -> Transaction {
        var scene = Transaction(contextId: compositorContextId)
        let screen = Bounds(w: 3840, h: 2160)
        for id: UInt64 in 1...5 {
            var layer = LayerCreated(
                nodeId: id, kind: .container, position: Point2D(),
                anchorPoint: Point2D(), bounds: screen)
            switch id {
            case 1:
                layer.visualStyle = VisualStyle(
                    backgroundColor: Color(r: 0.15, g: 0.22, b: 0.30, a: 1))
            case 3:
                layer.initialContent = .external(ClientSurfaceID(raw: 7))
            case 4:
                layer.bounds = Bounds(w: 3840, h: 28)
                layer.visualStyle = VisualStyle(
                    backgroundColor: Color(r: 0.24, g: 0.28, b: 0.32, a: 1))
            case 5:
                layer.position = Point2D(x: 1680, y: 930)
                layer.bounds = Bounds(w: 480, h: 300)
                layer.backdropAttachment = BackdropAttachment(
                    materialRole: .default, clearBlurSigma: 3,
                    blendingMode: .behindWindow, state: .active,
                    appearance: .auto, emphasized: false, mask: .none,
                    shape: .rect((0, 0, 480, 300)))
            default: break
            }
            scene.created.append(layer)
            scene.inserted.append(
                LayerInserted(nodeId: id, parentId: id == 3 || id == 4 ? 2 : 0, index: .max))
        }
        return scene
    }

    @Test func gpuHeadless_departureMatchesFullRedraw() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try store.ingest(scene()).get()
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 3840, height: 2160),
                pixelSize: .init(width: 3840, height: 2160), fractionalScale: 1))
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "DeparturePixelTests"
        ) { device, context, _ in
            func driver() throws -> FrameDriver {
                try requireValue(
                    unsafe FrameDriver(
                        context: context, resourceHost: SwiftResourceHost(),
                        wakeSink: RendererTestWakeSink()), "no driver")
            }
            let incremental = try driver()
            defer { incremental.shutdown() }
            let reference = try driver()
            defer { reference.shutdown() }
            let surface = unsafe incremental.recorder.makeOffscreenSurface(3840, 2160, .standard)
            let whole = unsafe reference.recorder.makeOffscreenSurface(3840, 2160, .standard)
            let history = FinalPassHistory()
            final class Slot {}
            let slot = Slot()
            var serial: UInt64 = 0
            // Different rows make stale pixels and a shifted snapshot visible.
            var bytes = [UInt8](repeating: 255, count: 3840 * 2160 * 4)
            for i in stride(from: 0, to: bytes.count, by: 4) {
                bytes[i] = UInt8(truncatingIfNeeded: i / 4 / 3840)
                bytes[i + 1] = UInt8(truncatingIfNeeded: i / 4)
                bytes[i + 2] = 64
            }
            let raster = nucleus.skia.makeRasterImageRGBA(3840, 2160, bytes.span)
            func resources(_ driver: FrameDriver) -> TestFrameResourceResolver {
                let resolver = TestFrameResourceResolver()
                let texture = unsafe driver.recorder.makeTextureImage(raster)
                unsafe resolver.textures[.init(role: .content, handle: .init(raw: 7))] = texture
                unsafe resolver.textures[.init(role: .snapshot, handle: .init(raw: 8))] = texture
                return resolver
            }
            let live = resources(incremental)
            let control = resources(reference)
            var prior: [UInt8] = []
            for step in 0...4 {
                var edit = Transaction(contextId: compositorContextId)
                if step == 1 {
                    var move = LayerPropertyUpdate(nodeId: 5)
                    move.position = Point2D(x: 1696, y: 930)
                    edit.propertyUpdates.append(move)
                } else if step == 2 || step == 3 {
                    if step == 2 {
                        var swap = LayerPropertyUpdate(nodeId: 3)
                        swap.content = .snapshot(SnapshotHandle(raw: 8))
                        edit.propertyUpdates.append(swap)
                    }
                    var root = LayerPropertyUpdate(nodeId: 2)
                    let scale: Float = step == 2 ? 0.995 : 0.975
                    root.transform = .scale(scale, scale, 1)
                    root.position = Point2D(x: 1920 * (1 - scale), y: 1080 * (1 - scale))
                    root.opacity = step == 2 ? 0.9 : 0.5
                    edit.propertyUpdates.append(root)
                } else if step == 4 {
                    edit.removed.append(LayerRemoved(nodeId: 2))
                }
                if step != 0 { try store.ingest(edit).get() }
                let snapshot = try requireValue(store.publish(), "no scene")
                store.markPresented()
                func draw(_ driver: FrameDriver, _ resolver: TestFrameResourceResolver, full: Bool)
                    throws -> [UInt8]
                {
                    serial += 1
                    resolver.textureCalls.removeAll(keepingCapacity: true)
                    let frame = driver.prepare(
                        FramePlanRequest(
                            snapshot: snapshot, damage: snapshot.damage, target: target,
                            frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: full)),
                        content: resolver, colorPipeline: FinalPassTests.sRGB8)
                    let output = unsafe full ? whole : surface
                    let variant = full ? "whole" : "partial"
                    let name = (1...3).contains(step) ? "repair-depart-\(step)-\(variant)" : nil
                    return try VulkanFrameCapture.record(name, device: device) {
                        let result = try unsafe requireValue(
                            driver.render(
                                frame, into: output, resolver: resolver,
                                finalPassTarget: full ? nil : history.target(for: slot)
                            ) { recording, _ in
                                unsafe context.submitAsync(recording, serial)
                            }, "departure rendering failed")
                        try requireTrue(result.submitted, "departure not submitted")
                        if step >= 2 {
                            try requireTrue(
                                !resolver.textureCalls.contains(
                                    .init(role: .content, handle: .init(raw: 7))),
                                "departed client still sampled at step \(step)")
                        }
                        if step == 2 {
                            try requireTrue(
                                resolver.textureCalls.contains(
                                    .init(role: .snapshot, handle: .init(raw: 8))),
                                "departure did not resolve the snapshot")
                        }
                        try requireTrue(
                            unsafe waitForGraphiteSerial(context: context, serial: serial),
                            "departure did not finish")
                        let pixels = try requireValue(
                            unsafe readGraphiteSurfaceRGBA(context: context, surface: output),
                            "no departure readback")
                        if let name {
                            try VulkanFrameCapture.save(
                                name, shown: pixels, repair: frame.damage.repair,
                                written: result.encoded.written)
                        }
                        driver.commitSubmittedSnapshot(output: 1)
                        return pixels
                    }
                }
                let shown = try draw(incremental, live, full: false)
                let expected = try draw(reference, control, full: true)
                try requireTrue(shown == expected, "departure differs at step \(step)")
                try requireTrue(shown != prior, "unchanged departure at step \(step)")
                prior = shown
            }
        }
    }
}
