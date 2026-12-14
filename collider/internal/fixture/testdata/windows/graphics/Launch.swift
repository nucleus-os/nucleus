import CRT
import GraphicsLaunch
import NucleusAppHostBundle
import NucleusGraphics
import NucleusLayers
import NucleusRenderHost
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import NucleusTextBackend
import NucleusUI

// Retain each revision's paint values before subsequent commits replace them.
// The publisher keeps the three unchanged labels' text leases until retirement.
private struct Frame {
    let root: UInt64
    let tree: LayerTree
    let paints: [PaintContentHandle: PaintContentStore.Content]

    init?(root: UInt64, tree: LayerTree, resources: SwiftResourceHost) {
        self.root = root
        self.tree = tree
        var paints: [PaintContentHandle: PaintContentStore.Content] = [:]
        for layer in tree.layers.values {
            switch layer.presentedContent() {
            case .none: continue
            case .paint(let handle):
                guard let paint = resources.paintContents.content(handle) else { return nil }
                paints[handle] = paint
            default: return nil
            }
        }
        self.paints = paints
    }

    var textHandles: Set<UInt64> {
        Set(
            paints.values.flatMap {
                $0.commands.filter { $0.kind == .textLayout }.map(\.textLayoutHandle)
            })
    }

    // This scene uses translation and rectangular subtree clips only.
    func draw(_ id: UInt64, on canvas: nucleus.skia.Canvas) -> Bool {
        guard let layer = tree.get(id), layer.animations.isEmpty,
            layer.composedTransform() == .identity, layer.effectiveOpacity() == 1,
            layer.effectiveScrollOffset() == Point2D()
        else { print("Unsupported panel layer", id); return false }
        canvas.save()
        defer { canvas.restore() }
        let p = layer.effectivePosition()
        let a = layer.effectiveAnchorPoint()
        let b = layer.effectiveBounds()
        let matrix: [Float] = [1, 0, p.x - a.x * b.w, 0, 1, p.y - a.y * b.h, 0, 0, 1]
        canvas.concat(matrix.span)
        if let clip = layer.model.properties.clip {
            guard clip.transform == .identity, clip.radii == (0, 0, 0, 0) else { return false }
            let (x, y, w, h) = clip.rect
            canvas.clipRect(.init(x: x, y: y, width: w, height: h), clip.antiAlias)
        }
        if case .paint(let handle) = layer.presentedContent() {
            guard let paint = paints[handle] else { return false }
            PaintRasterizer.draw(
                commands: paint.commands, payload: paint.payload,
                onto: canvas, scaleX: 1, scaleY: 1,
                resolveImage: { _ in nil }, resolveEffect: { _ in nil })
        }
        for child in layer.children {
            guard draw(child, on: canvas) else { return false }
        }
        return true
    }
}

@MainActor
private func panels(_ publisher: ViewLayerPublisher, store: RetainedTreeStore) throws -> [Frame] {
    func rgb(_ value: UInt32) -> Color {
        Color(
            Float(value >> 16) / 255, Float((value >> 8) & 255) / 255, Float(value & 255) / 255, 1)
    }
    let root = View()
    root.frame = Rect(x: 0, y: 0, width: 384, height: 224)
    var palette = Palette.standard(for: .dark)
    palette.primary = rgb(0x38BDA6)
    palette.surfaceVariant = rgb(0x53647B)
    palette.onPrimary = rgb(0xFFFFFF)
    palette.onSurfaceVariant = rgb(0xFFFFFF)
    root.palette = palette

    let card = View()
    card.frame = Rect(x: 80, y: 12, width: 288, height: 200)
    card.backgroundColor = rgb(0x182234)
    card.cornerRadius = 16
    root.addSubview(card)
    let selection = View()
    selection.backgroundColor = rgb(0x2E405A)
    selection.cornerRadius = 8
    card.addSubview(selection)
    let toggle = Toggle()
    toggle.frame = Rect(origin: Point(x: 222, y: 56), size: toggle.intrinsicContentSize)
    card.addSubview(toggle)
    let progress = ProgressIndicator()
    progress.frame = Rect(x: 24, y: 164, width: 240, height: 12)
    card.addSubview(progress)
    for (value, x, y) in [
        ("Transfers", 24.0, 32.0), ("Automatic sync", 28, 73), ("Downloads", 28, 113),
    ] {
        let label = Label(value)
        label.font = Font(descriptor: FontDescriptor(familyName: "Panel Roboto", pointSize: 16))
        label.textColor = rgb(0xFFFFFF)
        card.addSubview(label)
        label.placeBaseline(at: y, x: x, width: 180)
    }

    var frames: [Frame] = []
    for (index, width) in [0.0, 3, 48, 105, 135, 192, 237, 240].enumerated() {
        selection.frame = Rect(x: 16, y: index.isMultiple(of: 2) ? 48 : 88, width: 256, height: 38)
        toggle.isOn = index % 4 >= 2
        progress.progress = width / 240
        let before = store.revision
        let published = try publisher.publish(roots: [root])
        let metrics = publisher.lastMetrics
        print(
            "Panel publication", index, "revision", store.revision, "created",
            metrics.layersCreated, "updates", metrics.propertyUpdates, "new paints",
            metrics.registrationsCreated)
        guard let content = published.first, content.visible, store.revision == before + 1,
            let frame = Frame(
                root: content.rootLayerID, tree: store.snapshot(), resources: store.resourceHost),
            frame.textHandles.count == 3, frame.paints.count == 8,
            store.resourceHost.paintContents.count == frame.paints.count
        else { return [] }
        if let previous = frames.last {
            // Moving the selection and changing the reveal are property
            // updates. Only a switch change needs fresh paint.
            let changed = frame.paints.keys.filter { previous.paints[$0] == nil }.count
            guard frame.root == previous.root, frame.tree.layers.keys == previous.tree.layers.keys,
                frame.textHandles == previous.textHandles, metrics.layersCreated == 0,
                changed == (index.isMultiple(of: 2) ? 1 : 0),
                metrics.registrationsCreated == UInt64(changed)
            else { return [] }
        }
        frames.append(frame)
        _ = try publisher.publish(roots: [root])
        guard store.revision == before + 1, publisher.lastMetrics.commits == 0,
            publisher.lastMetrics.registrationsCreated == 0,
            publisher.lastMetrics.cleanSubtreesSkipped == 1
        else { return [] }
    }
    return frames
}

@main
struct Launch {
    private final class Replay {
        let frames: [Frame]
        var calls = 0
        init(_ frames: [Frame]) { self.frames = frames }
    }

    @MainActor
    private static func drawPanel() -> Bool {
        let gray = Color(0.5, 0.5, 0.5, 1).components(in: .extendedLinearSRGB)
        guard abs(gray.r - 0.21404114) < 0.000001, graphics.prepareText() else { return false }
        weak var witness: Replay?
        var handles: Set<UInt64> = []
        let resources = SwiftResourceHost()
        do {
            let services = UIHostServices.inMemory()
            guard SkiaTextLayoutBackend.install(in: services.textSystem) else { return false }
            let runtime = NucleusAppHostBundle(resourceHost: resources).layersHost
            let store = RetainedTreeStore(resourceHost: resources)
            let sink = RenderCommitSink(store: store, resourceHost: resources, runtimeHost: runtime)
            let layers = try NucleusLayers.Context(commitSink: sink)
            let publisher = ViewLayerPublisher(context: layers)
            let ui = UIContext(services: services, runtimeHost: runtime)
            let frames = try ui.construct { try panels(publisher, store: store) }
            guard frames.count == 8 else { return false }
            let replay = Replay(frames)
            witness = replay
            handles = frames[0].textHandles
            guard handles.allSatisfy({ graphics.hasLayout($0) }),
                drawPanel(replay), replay.calls == 16
            else { return false }
            store.markPresented()
            try publisher.invalidate()
            guard store.tree.layers.isEmpty else { return false }
        } catch {
            print("Publication failed", error)
            return false
        }
        guard witness == nil, resources.paintContents.count == 0 else { return false }
        for handle in handles {
            guard !graphics.hasLayout(handle) else { return false }
        }
        print("Retired 16 callbacks and released the tree, paint content and text layouts")
        return true
    }

    private static func drawPanel(_ replay: Replay) -> Bool {
        graphics.drawD3D12(
            .init { canvas, index in
                guard Int(index) == replay.calls % replay.frames.count, canvas.isValid() else {
                    return false
                }
                replay.calls += 1
                let frame = replay.frames[Int(index)]
                return frame.draw(frame.root, on: canvas)
            })
    }

    // These are fixture arguments. No public selection API is implied.
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        let request = arguments.first ?? "auto"
        let preferred = arguments.dropFirst().first ?? "d3d12"
        let candidates =
            request == "auto" ? [preferred, preferred == "vulkan" ? "d3d12" : "vulkan"] : [request]
        for candidate in candidates {
            let ok: Bool
            switch candidate {
            case "vulkan":
                guard graphics.hasVulkan() else {
                    print("Vulkan was not packaged")
                    continue
                }
                ok = graphics.drawVulkan()
            case "d3d12":
                guard graphics.hasCompiler() else {
                    print("D3D12 requires the packaged DXC libraries")
                    continue
                }
                ok = drawPanel()
            default:
                print("Unknown graphics request", candidate)
                exit(2)
            }
            // A failure after committing a device is terminal.
            guard ok else { exit(1) }
            print(candidate == "vulkan" ? "Graphite Vulkan complete" : "Graphite D3D12 complete")
            return
        }
        print("Unavailable graphics request")
        exit(2)
    }
}
