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

@MainActor
private final class Panel {
    private let root = View()
    private let selection = View()
    private let toggle = Toggle()
    private let progress = ProgressIndicator()
    private let publisher: ViewLayerPublisher
    private let store: RetainedTreeStore
    private let widths = [0.0, 3, 48, 105, 135, 192, 237, 240]
    private let target = RenderTargetAssembly.make(
        OutputTargetMetadata(
            outputId: 1, logicalRect: .init(width: 384, height: 224),
            pixelSize: .init(width: 384, height: 224), fractionalScale: 1))

    // The presenter has two slots. A later commit can replace paint while
    // the previous slot is waiting for its D3D12 fence.
    private struct Submission {
        let revision: UInt64
        let paints: [PaintContentHandle: PaintContentStore.Content]
    }
    private var pending: [Submission] = []
    private var layerIDs: Set<UInt64> = []
    private var registrations: Set<PaintContentHandle> = []
    private(set) var textHandles: Set<UInt64> = []
    private(set) var retired = 0

    init(publisher: ViewLayerPublisher, store: RetainedTreeStore) {
        self.publisher = publisher
        self.store = store
        func rgb(_ value: UInt32) -> Color {
            Color(
                Float(value >> 16) / 255, Float((value >> 8) & 255) / 255, Float(value & 255) / 255,
                1)
        }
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
        selection.backgroundColor = rgb(0x2E405A)
        selection.cornerRadius = 8
        card.addSubview(selection)
        toggle.frame = Rect(origin: Point(x: 222, y: 56), size: toggle.intrinsicContentSize)
        card.addSubview(toggle)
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
    }

    func record(_ index: Int, on canvas: nucleus.skia.Canvas) throws -> Bool {
        guard canvas.isValid(), pending.count == (index == 0 ? 0 : 1),
            index == (retired + pending.count) % widths.count
        else {
            print("Unexpected panel slot", index, retired, pending.count)
            return false
        }
        selection.frame = Rect(x: 16, y: index.isMultiple(of: 2) ? 48 : 88, width: 256, height: 38)
        toggle.isOn = index % 4 >= 2
        progress.progress = widths[index] / 240
        let before = store.revision
        let published = try publisher.publish(roots: [root])
        let metrics = publisher.lastMetrics
        let context = NucleusRenderModel.ContextID(raw: publisher.context.id.rawValue)
        guard let content = published.first, content.visible, store.revision == before + 1,
            store.presentDirty, store.tree.contains(content.rootLayerID, in: context)
        else { return false }
        _ = try publisher.publish(roots: [root])
        guard store.revision == before + 1, publisher.lastMetrics.commits == 0,
            publisher.lastMetrics.registrationsCreated == 0,
            publisher.lastMetrics.cleanSubtreesSkipped == 1
        else {
            print("Unexpected clean publication")
            return false
        }

        let damage = store.takeFrameDamage()
        let plan = PresentationWalk.buildFramePlan(
            tree: store.tree, damage: damage, target: target,
            frame: FrameInfo(
                outputId: target.outputId, width: target.pixelSize.width,
                height: target.pixelSize.height,
                frameSerial: store.revision, fullDamage: true),
            rootContexts: [context], rootLayerIDs: [content.rootLayerID])
        let requests = plan.resourceSummary.paintRequests
        print(
            "Panel plan", store.revision, "ops", plan.ops.count, "paints", requests.count,
            "new", metrics.registrationsCreated, "pending", pending.count)
        guard requests.count == (index == 0 ? 7 : 8), plan.ops.count == requests.count,
            store.resourceHost.paintContents.count == 8
        else { return false }
        var paints: [PaintContentHandle: PaintContentStore.Content] = [:]
        for request in requests {
            let handle = PaintContentHandle(raw: request.reference.handle.raw)
            guard let paint = store.resourceHost.paintContents.content(handle) else { return false }
            paints[handle] = paint
        }
        let ids = Set(store.tree.layers.keys)
        let handles = Set(
            paints.values.flatMap {
                $0.commands.filter { $0.kind == .textLayout }.map(\.textLayoutHandle)
            })
        let current = Set(
            store.tree.layers.values.compactMap { layer -> PaintContentHandle? in
                if case .paint(let handle) = layer.presentedContent() { return handle }
                return nil
            })
        guard current.count == 8, handles.count == 3, handles.allSatisfy({ graphics.hasLayout($0) })
        else { return false }
        if before == 0 {
            guard metrics.layersCreated == 10, metrics.registrationsCreated == 8 else {
                return false
            }
            layerIDs = ids
            textHandles = handles
        } else {
            let changed = current.subtracting(registrations).count
            guard ids == layerIDs, handles == textHandles, metrics.layersCreated == 0,
                metrics.propertyUpdates == 2,
                changed == (index.isMultiple(of: 2) ? 1 : 0),
                metrics.registrationsCreated == UInt64(changed)
            else { return false }
            if let previous = pending.first {
                let replaced = previous.paints.keys.filter { !current.contains($0) }
                guard replaced.count == changed,
                    replaced.allSatisfy({ store.resourceHost.paintContents.content($0) == nil })
                else { return false }
            }
        }
        registrations = current
        for op in plan.ops {
            guard case .textureQuad(let quad) = op, quad.role == .paint,
                let texture = quad.texture,
                let paint = paints[PaintContentHandle(raw: texture.raw)],
                quad.alpha == 1, quad.foregroundVibrancy == nil,
                quad.blendMode == .srcOver
            else { return false }
            // This panel has unit scale and only rectangular reveals.
            let dst = quad.unclippedPaintDestination ?? quad.dst
            let src = quad.src
            guard quad.maskRRect.map({ $0.rect == dst }) ?? true,
                (src.w == 0 && src.h == 0) || (src.w == dst.w && src.h == dst.h)
            else { return false }
            canvas.save()
            let visible = quad.dst
            canvas.clipRect(
                .init(x: visible.x, y: visible.y, width: visible.w, height: visible.h), false)
            if let mask = quad.maskRRect {
                canvas.clipRRect(
                    .init(x: dst.x, y: dst.y, width: dst.w, height: dst.h),
                    .init(
                        topLeft: mask.radii.0, topRight: mask.radii.1,
                        bottomRight: mask.radii.2, bottomLeft: mask.radii.3), true)
            }
            let matrix: [Float] = [1, 0, dst.x - src.x, 0, 1, dst.y - src.y, 0, 0, 1]
            canvas.concat(matrix.span)
            PaintRasterizer.draw(
                commands: paint.commands, payload: paint.payload,
                onto: canvas, scaleX: 1, scaleY: 1,
                resolveImage: { _ in nil }, resolveEffect: { _ in nil })
            canvas.restore()
        }
        pending.append(Submission(revision: store.revision, paints: paints))
        return true
    }

    func retire(_ index: Int) -> Bool {
        guard index == retired % widths.count, let first = pending.first,
            first.revision == UInt64(retired + 1), store.presentDirty,
            first.paints.count == (index == 0 ? 7 : 8),
            pending.count == (index == widths.count - 1 ? 1 : 2)
        else { return false }
        pending.removeFirst()
        retired += 1
        if first.revision == store.revision { store.markPresented() }
        return store.presentDirty == !pending.isEmpty
    }
}

@main
struct Launch {
    @MainActor
    private static func drawPanel() -> Bool {
        let gray = Color(0.5, 0.5, 0.5, 1).components(in: .extendedLinearSRGB)
        guard abs(gray.r - 0.21404114) < 0.000001, graphics.prepareText() else { return false }
        weak var witness: Panel?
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
            let panel = ui.construct { Panel(publisher: publisher, store: store) }
            witness = panel
            // Both callbacks run synchronously on the calling main actor.
            let ok = ui.construct {
                graphics.drawD3D12(
                    .init { canvas, index in
                        do {
                            return try panel.record(Int(index), on: canvas)
                        } catch {
                            print("Publication failed", error)
                            return false
                        }
                    },
                    .init { index in panel.retire(Int(index)) })
            }
            guard ok, panel.retired == 16, !store.presentDirty else { return false }
            handles = panel.textHandles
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
        print("Retired 16 revisions and released the tree, paint content and text layouts")
        return true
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
