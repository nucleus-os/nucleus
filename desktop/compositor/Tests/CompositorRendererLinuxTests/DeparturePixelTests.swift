import FrameExecution
import FramePlanning
import NucleusGraphics
import RenderModel
import Testing
import VulkanC

/// Exercise the renderer's transition from a live client to its immutable
/// snapshot. Step the root transform directly so capture never depends on
/// wall time or the spring's sampling frequency.
@MainActor
@Suite struct DeparturePixelTests {
    private static let side: Float = 1024
    private static let snapshot = SnapshotHandle(raw: 8)

    /// A window with a title bar over a ground, and a clear blur over both.
    private static func scene() -> Transaction {
        var scene = Transaction(contextId: compositorContextId)
        for id: UInt64 in 1...5 {
            var layer = FrameDriverTests.layer(id, x: 0, y: 0, w: side, h: side)
            switch id {
            case 1:
                layer.visualStyle = VisualStyle(
                    backgroundColor: Color(r: 0.15, g: 0.22, b: 0.30, a: 1))
            case 3:
                layer.initialContent = .external(ClientSurfaceID(raw: RepairPixelTests.client))
            case 4:
                layer.bounds = Bounds(w: side, h: 28)
                layer.visualStyle = VisualStyle(
                    backgroundColor: Color(r: 0.24, g: 0.28, b: 0.32, a: 1))
            case 5:
                layer.position = Point2D(x: 340, y: 400)
                layer.bounds = Bounds(w: 240, h: 150)
                layer.backdropAttachment = BackdropAttachment(
                    materialRole: .default, clearBlurSigma: 3,
                    blendingMode: .behindWindow, state: .active,
                    appearance: .auto, emphasized: false, mask: .none,
                    shape: .rect((0, 0, 240, 150)))
            default: break
            }
            scene.created.append(layer)
            scene.inserted.append(
                LayerInserted(nodeId: id, parentId: id == 3 || id == 4 ? 2 : 0, index: .max))
        }
        return scene
    }

    @Test func gpuHeadless_departureMatchesFullRedraw() throws {
        try withNativeFrames(Self.scene(), side: UInt32(Self.side)) { frames in
            frames.pipeline = FinalPassTests.sRGB8
            // Different rows make stale pixels and a shifted snapshot visible.
            let side = Int(Self.side)
            var pixels = [UInt8](repeating: 255, count: side * side * 4)
            for at in 0..<side * side {
                pixels[at * 4] = UInt8(truncatingIfNeeded: at / side)
                pixels[at * 4 + 1] = UInt8(truncatingIfNeeded: at)
                pixels[at * 4 + 2] = 64
            }
            let content = try frames.composer.makeImage(
                width: Int32(side), height: Int32(side), format: VK_FORMAT_R8G8B8A8_UNORM,
                pixels: pixels)
            frames.commit(content)
            frames.inputs.images[
                .texture(.init(role: .snapshot, handle: .init(raw: Self.snapshot.raw)))] = content
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            var prior: [UInt8] = []
            for step in 0...4 {
                var edit = Transaction(contextId: compositorContextId)
                switch step {
                case 1:
                    var move = LayerPropertyUpdate(nodeId: 5)
                    move.position = Point2D(x: 356, y: 400)
                    edit.propertyUpdates = [move]
                case 2, 3:
                    if step == 2 {
                        var swap = LayerPropertyUpdate(nodeId: 3)
                        swap.content = .snapshot(Self.snapshot)
                        edit.propertyUpdates.append(swap)
                    }
                    var root = LayerPropertyUpdate(nodeId: 2)
                    let scale: Float = step == 2 ? 0.995 : 0.975
                    root.transform = .scale(scale, scale, 1)
                    root.position = Point2D(
                        x: Self.side / 2 * (1 - scale), y: Self.side / 2 * (1 - scale))
                    root.opacity = step == 2 ? 0.9 : 0.5
                    edit.propertyUpdates.append(root)
                case 4: edit.removed = [LayerRemoved(nodeId: 2)]
                default: break
                }
                if step != 0 { try frames.edit(edit) }
                let rendered = try frames.render(
                    frames.prepare(), into: image, history: history,
                    named: (1...3).contains(step) ? "native-departure-\(step)" : nil)
                frames.answer()
                // The client is gone once its snapshot stands in for it.
                if step >= 2 { #expect(rendered.clients.sampled.isEmpty, "step \(step)") }
                let expected = try frames.converted(frames.redraw())
                guard try frames.compare(image, expected, "step \(step)") else { return }
                let shown = try frames.pixels(of: image)
                #expect(shown != prior, "step \(step) changed nothing")
                prior = shown
            }
        }
    }
}
