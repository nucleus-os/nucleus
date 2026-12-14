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
    private let registry = TextureRegistry()
    private lazy var producer = TextureProducer(registry: registry)
    private var textures: [UInt64: UInt64] = [:]
    private(set) var generations = 0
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
        let images: [PlanTextureReference: nucleus.skia.Image]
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

    func record(_ index: Int, recorder: nucleus.skia.Recorder, on surface: nucleus.skia.Surface)
        throws -> Bool
    {
        let canvas = surface.getCanvas()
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
        producer.retainOnly(liveLayerIds: ids)
        var images: [PlanTextureReference: nucleus.skia.Image] = [:]
        var replacements = 0
        for request in requests {
            let ref = request.reference
            guard ref.role == .paint, let paint = paints[PaintContentHandle(raw: ref.handle.raw)],
                paint.imageDependencies.isEmpty, !paint.needsExtendedRange,
                let width = Int32(exactly: paint.width.rounded(.up)),
                let height = Int32(exactly: paint.height.rounded(.up)),
                let handle = producer.producePaintCommands(
                    recorder: recorder, layerId: request.layerID, revision: ref.handle.raw,
                    commands: paint.commands, payload: paint.payload,
                    authoredWidth: paint.width, authoredHeight: paint.height,
                    contentWidth: width, contentHeight: height, range: .standard,
                    localDamage: request.localDamage, resolveImage: { _ in nil },
                    resolveEffect: { _ in nil }),
                let image = registry.resolve(.renderer(handle)), image.isValid()
            else {
                print("Failed panel texture", request.layerID)
                return false
            }
            if let prior = textures.updateValue(handle, forKey: request.layerID), prior != handle {
                guard registry.resolve(.renderer(prior)) == nil else { return false }
                replacements += 1
            }
            images[ref] = image
        }
        let stats = producer.drainStats()
        let (drawn, backdrops) = FramePlanRenderer.composite(
            ops: plan.ops, onto: canvas, snapshot: { surface.snapshotImage() },
            resolveTexture: { images[$0] }, resolveShadow: { _ in nil })
        print(
            "Panel cache", index, "drawn", drawn, "repaint", stats.paintRepaint,
            "registered", registry.count)
        // Seven cold layers, the first visible fill, then only switch changes.
        let expected: [UInt64] = [7, 1, 1, 0, 1, 0, 1, 0]
        guard drawn == plan.ops.count, backdrops == 0, registry.count == requests.count,
            textures.count == registry.count,
            replacements == (index >= 2 && index.isMultiple(of: 2) ? 1 : 0),
            stats.paintRepaint == expected[index]
        else { return false }
        pending.append(Submission(revision: store.revision, paints: paints, images: images))
        return true
    }

    func retire(_ index: Int) -> Bool {
        guard index == retired % widths.count, let first = pending.first,
            first.revision == UInt64(retired + 1), store.presentDirty,
            first.paints.count == (index == 0 ? 7 : 8), first.images.count == first.paints.count,
            pending.count == (index == widths.count - 1 ? 1 : 2)
        else { return false }
        pending.removeFirst()
        retired += 1
        if first.revision == store.revision { store.markPresented() }
        return store.presentDirty == !pending.isEmpty
    }

    func releaseGeneration() -> Bool {
        let complete = pending.isEmpty && retired == (generations + 1) * widths.count
        pending.removeAll()
        producer.retainOnly(liveLayerIds: [])
        textures.removeAll()
        generations += 1
        print("Panel generation", generations, "remaining textures", registry.count)
        return complete && registry.count == 0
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
                    .init { recorder, surface, index in
                        do {
                            return try panel.record(Int(index), recorder: recorder, on: surface)
                        } catch {
                            print("Publication failed", error)
                            return false
                        }
                    },
                    .init { index in panel.retire(Int(index)) },
                    .init { panel.releaseGeneration() })
            }
            guard ok, panel.generations == 2, panel.retired == 16, !store.presentDirty else {
                return false
            }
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
