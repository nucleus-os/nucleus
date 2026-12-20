internal import FramePlanning
import CRT
import GraphicsLaunch
import AppHostBundle
import NucleusGraphics
import Layers
import RenderHost
import RenderModel
import SkiaGraphiteBridge
import TextBackend
import NucleusUI
import NucleusRendering
import WinSDK
import WindowsMainQueue

// The worker and host share only the kernel event. Both retain this owner.
private final class WakeEvent: AsyncRenderWakeSink, @unchecked Sendable {
    fileprivate let event = CreateEventW(nil, false, false, nil)!

    func signalRenderWork() {
        precondition(SetEvent(event))
    }

    func wait() -> Bool {
        WaitForSingleObject(event, 10_000) == WAIT_OBJECT_0
    }

    deinit { CloseHandle(event) }
}

// Only the host pumps messages. A queue drain runs one Dispatch snapshot,
// so callbacks that enqueue more work must wake a subsequent turn.
@MainActor
private final class WindowLoop {
    enum Demand: Equatable {
        case key, completion, drained, quit(Int32)
    }

    let worker = WakeEvent()
    let owner = GetCurrentThreadId()
    private let mainQueue = borrowMainQueueEvent()!

    func next(until deadline: UInt64) -> Demand? {
        precondition(GetCurrentThreadId() == owner)
        var handles: [HANDLE?] = [worker.event, mainQueue]
        while true {
            let now = GetTickCount64()
            guard now < deadline else { return nil }
            let result = MsgWaitForMultipleObjectsEx(
                2, &handles, DWORD(deadline - now), DWORD(QS_ALLINPUT), DWORD(MWMO_INPUTAVAILABLE))
            if result == WAIT_OBJECT_0 { return .completion }
            let drain = result == WAIT_OBJECT_0 + 1
            guard drain || result == WAIT_OBJECT_0 + 2 else { return nil }
            if drain { drainMainQueue() }
            // Give pending input a turn even if Dispatch immediately wakes again.
            var message = MSG()
            if PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                if message.message == WM_QUIT {
                    return .quit(Int32(truncatingIfNeeded: message.wParam))
                }
                TranslateMessage(&message)
                DispatchMessageW(&message)
                if message.message == WM_KEYDOWN && message.wParam == VK_RIGHT {
                    var bounds = RECT()
                    guard let window = message.hwnd,
                        GetWindowThreadProcessId(window, nil) == owner,
                        GetClientRect(window, &bounds), bounds.right == 384, bounds.bottom == 224
                    else { return nil }
                    return .key
                }
            }
            if drain { return .drained }
        }
    }

    func verifyShutdown() -> Bool {
        let deadline = GetTickCount64() + 10_000
        var cancelled = false
        let pending = Task { @MainActor in
            precondition(GetCurrentThreadId() == owner)
            PostQuitMessage(37)
            do {
                try await Task.sleep(for: .seconds(60))
            } catch is CancellationError {
                cancelled = GetCurrentThreadId() == owner
            } catch {}
        }
        defer { pending.cancel() }
        var quitting = false
        while let demand = next(until: deadline) {
            switch demand {
            case .quit(37) where !quitting:
                quitting = true
                pending.cancel()
            case .key, .quit:
                return false
            case .drained, .completion:
                if cancelled { return quitting }
            }
        }
        return false
    }
}

// No recorder, texture or panel reference crosses suspension.
@MainActor
private final class InputUpdate {
    private(set) var ready = false

    func schedule(owner: DWORD) -> Task<Void, Never> {
        Task { @MainActor in
            precondition(GetCurrentThreadId() == owner)
            do {
                try await Task.sleep(for: .milliseconds(1))
                try Task.checkCancellation()
            } catch {
                return
            }
            precondition(GetCurrentThreadId() == owner)
            ready = true
        }
    }
}

private func verifyCancellation(_ source: ImageSource) -> Bool {
    let entered = WakeEvent()
    let resume = WakeEvent()
    let wake = WakeEvent()
    let queue = ImageDecodeQueue(wakeSink: wake) { source in
        entered.signalRenderWork()
        guard resume.wait() else { return .failure(.decodeFailure) }
        return ImageDecodeQueue.decodeRaw(source)
    }
    defer {
        resume.signalRenderWork()
        queue.shutdown()
    }
    guard queue.submit(handle: 1, generation: 1, source: source), entered.wait(),
        queue.submit(handle: 2, generation: 1, source: source)
    else { return false }
    queue.cancel(handle: 1)
    queue.cancel(handle: 2)
    guard wake.wait(), cancelled(queue.drain(), handle: 2) else { return false }
    resume.signalRenderWork()
    guard wake.wait(), cancelled(queue.drain(), handle: 1), queue.shutdown().isEmpty,
        !queue.hasWorkers, !queue.submit(handle: 1, generation: 2, source: source)
    else { return false }
    print("Cancelled pending and running decodes and joined worker")
    return true
}

private func cancelled(_ results: [ImageDecodeCompletion], handle: UInt64) -> Bool {
    guard results.count == 1, results[0].handle == handle, results[0].generation == 1,
        case .failure(.cancellation) = results[0].result
    else { return false }
    return true
}

@MainActor
private final class Badge: View {
    var image = ImageHandle()
    private let indicator = Rect(x: 24, y: 0, width: 16, height: 8)
    var active = false {
        didSet {
            if active != oldValue { setNeedsDisplay(indicator) }
        }
    }

    override func draw(in context: GraphicsContext) {
        context.draw(image, in: Rect(x: 0, y: 0, width: 16, height: 8))
        context.fill(indicator, with: .color(active ? Color(0, 1, 0, 1) : Color(1, 0, 0, 1)))
    }

    static func source(reversed: Bool) -> ImageSource {
        var bytes: [UInt8] = []
        for y in 0..<8 {
            for x in 0..<16 {
                let yellow = ((x / 8 + y / 4) % 2 == 0) != reversed
                bytes += yellow ? [0, 255, 255, 255] : [255, 0, 255, 255]
            }
            bytes += [1, 2, 3, 4]
        }
        return ImageSource(
            content: .raw(
                RawPixelBuffer(width: 16, height: 8, rowStride: 68, order: .bgra, pixels: bytes)))
    }
}

@MainActor
private final class Panel: FrameResourceResolver {
    private let root = View()
    private let badge = Badge()
    private var manager: ImageResourceManager?
    let loop = WindowLoop()
    private var outputs = OutputPresentationLedger()
    private var accumulator: OutputAccumulator?
    private var previous: [LayerAppearance: LayerFrameSnapshot]?
    private var upload: nucleus.skia.Image?
    private var imageLookups = 0
    private let selection = View()
    private let toggle = Toggle()
    private let progress = ProgressIndicator()
    private let publisher: ViewLayerPublisher
    private let store: RetainedTreeStore
    private let registry = TextureRegistry()
    private lazy var producer = TextureProducer(registry: registry)
    private var textures: [UInt64: UInt64] = [:]
    private(set) var generations = 0
    private let widths = [0.0, 3, 48, 105, 135, 192, 192, 240]
    private let target = RenderTargetAssembly.make(
        OutputTargetMetadata(
            outputId: 1, logicalRect: .init(width: 384, height: 224),
            pixelSize: .init(width: 384, height: 224), fractionalScale: 1))

    // The presenter has two slots. A later commit can replace paint while
    // the previous slot is waiting for its D3D12 fence.
    private struct Submission {
        let serial: UInt64
        let revision: UInt64
        let resourceRevision: UInt64
        let paints: [PaintContentHandle: PaintContentStore.Content]
        let images: [PlanTextureReference: nucleus.skia.Image]
        let source: nucleus.skia.Image
        let overlay: nucleus.skia.Image
    }
    private var pending: [Submission] = []
    private struct Prepared {
        let binding: OutputPresentationLedger.Binding
        let plan: FramePlan
        let paints: [PaintContentHandle: PaintContentStore.Content]
        let revision: UInt64
        let resourceRevision: UInt64
    }
    private var planned: Prepared?
    private var recorded: Submission?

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
        badge.frame = Rect(x: 208, y: 20, width: 40, height: 8)
        badge.image = ImageHandle(
            id: store.resourceHost.images.register(Badge.source(reversed: false)))
        card.addSubview(badge)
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

    func hasPendingAcquire(forClientSurfaceID surfaceID: UInt64) -> Bool { false }

    func texture(for reference: PlanTextureReference) -> nucleus.skia.Image? { nil }

    func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content? {
        store.resourceHost.paintContents.content(handle)
    }

    func paintImage(for handle: UInt64, outputID: UInt64) -> nucleus.skia.Image? {
        guard handle == badge.image.id, outputID == target.outputId,
            let source = store.resourceHost.images.source(handle)
        else { return nil }
        imageLookups += 1
        return manager?.image(handle: handle, source: source, outputID: outputID)
    }

    private func needsFrame(_ invalidation: OutputPresentationInvalidation) -> Bool {
        OutputPresentationLedger.shouldRenderOutput(
            hasPendingDamage: invalidation.treeRevisionChanged,
            forced: invalidation.forceFullDamage, wantsPresent: false,
            needsInitialFrame: accumulator == nil)
    }

    // The fixture posts one scripted input per available slot. No texture
    // is acquired until both the tree and its required image are ready.
    func prepare(_ index: Int, recorder: nucleus.skia.Recorder) throws -> Bool {
        let images = store.resourceHost.images
        let id = badge.image.id
        let output = target.outputId
        guard planned == nil, recorded == nil, pending.count == (index == 0 ? 0 : 1),
            index == (retired + pending.count) % widths.count
        else { return false }
        if index == 0 {
            guard manager == nil else { return false }
            outputs.attach(output)
            manager = ImageResourceManager(
                recorder: recorder,
                decodeQueue: ImageDecodeQueue(
                    wakeSink: loop.worker, decodeOperation: ImageDecodeQueue.decodeRaw))
        }
        guard let manager else { return false }
        let input = InputUpdate()
        var task: Task<Void, Never>?
        defer { task?.cancel() }
        let deadline = GetTickCount64() + 10_000
        var updated = false
        var retrying = false
        var ignoredIdleWake = false
        while let demand = loop.next(until: deadline) {
            switch demand {
            case .quit(let code):
                PostQuitMessage(code)
                return false
            case .key:
                guard task == nil else { return false }
                task = input.schedule(owner: loop.owner)
                continue
            case .drained:
                guard input.ready, !updated else { continue }
                guard ignoredIdleWake == (index == 1) else { return false }
                updated = true
                if index == 4 {
                    // Replace a completed retry before allowing its upload.
                    guard manager.retry(handle: id) else { return false }
                    retrying = true
                } else if index == 6 {
                    guard images.replace(id, with: Badge.source(reversed: false)) else {
                        return false
                    }
                }
            case .completion:
                if retrying {
                    guard images.replace(id, with: Badge.source(reversed: true)) else {
                        return false
                    }
                    retrying = false
                }
            }
            manager.apply(images.takeMutations())
            let changed = manager.drainCompletions()
            if !updated {
                guard changed.isEmpty,
                    !needsFrame(
                        outputs.invalidation(
                            outputID: output, treeRevision: store.revision, lockGeneration: 0,
                            resourceGeneration: manager.outputRevision(output)))
                else { return false }
                ignoredIdleWake = true
                print("Ignored idle wake", index)
                continue
            }
            guard let source = images.source(id) else { return false }
            if let image = manager.image(handle: id, source: source, outputID: output) {
                guard !retrying, case .ready(let generation) = manager.phase(for: id),
                    image.isValid(), image.width() == 16, image.height() == 8,
                    !manager.isExtendedRange(handle: id)
                else { return false }
                guard (demand == .completion) == [0, 4, 6].contains(index) else { return false }
                if demand == .completion {
                    guard changed == [output],
                        outputs.needsResourceGeneration(
                            manager.outputRevision(output), outputID: output)
                    else { return false }
                    print("Badge upload", index, "generation", generation)
                } else if !changed.isEmpty {
                    return false
                }
                upload = image
                return try planFrame(index, manager: manager)
            }
            guard changed.isEmpty, manager.residency(for: id) == .pending else { return false }
        }
        print("Panel event loop stopped", index)
        return false
    }

    private func planFrame(_ index: Int, manager: ImageResourceManager) throws -> Bool {
        let resourceOnly = index == 6
        if !resourceOnly {
            selection.frame = Rect(
                x: 16, y: index.isMultiple(of: 2) ? 48 : 88, width: 256, height: 38)
            toggle.isOn = index % 4 >= 2
            progress.progress = widths[index] / 240
            badge.active = [false, true, true, false, true, true, true, false][index]
        }
        let before = store.revision
        let expectedRevision = resourceOnly ? before : before + 1
        let published = try publisher.publish(roots: [root])
        let metrics = publisher.lastMetrics
        if resourceOnly && metrics.commits != 0 { return false }
        let context = RenderModel.ContextID(raw: publisher.context.id.rawValue)
        guard let content = published.first, content.visible, store.revision == expectedRevision,
            store.presentDirty, store.tree.contains(content.rootLayerID, in: context)
        else { return false }
        _ = try publisher.publish(roots: [root])
        guard store.revision == expectedRevision, publisher.lastMetrics.commits == 0,
            publisher.lastMetrics.registrationsCreated == 0,
            publisher.lastMetrics.cleanSubtreesSkipped == 1
        else {
            print("Unexpected clean publication")
            return false
        }

        guard let scene = store.publish() else { return false }
        outputs.publish(scene)
        guard let binding = outputs.entries[target.outputId]?.binding else { return false }
        let stagedResourceRevision = manager.outputRevision(target.outputId)
        let invalidation = outputs.invalidation(
            outputID: target.outputId, treeRevision: store.revision,
            lockGeneration: 0, resourceGeneration: stagedResourceRevision)
        guard needsFrame(invalidation),
            invalidation.treeRevisionChanged == !resourceOnly,
            invalidation.resourceGenerationChanged == [0, 4, 6].contains(index)
        else { return false }
        let plan = PresentationWalk.buildFramePlan(
            tree: scene.tree, damage: outputs.entries[target.outputId]?.damage, target: target,
            frame: FrameInfo(
                outputId: target.outputId, width: target.pixelSize.width,
                height: target.pixelSize.height,
                frameSerial: UInt64(retired + pending.count + 1),
                fullDamage: invalidation.forceFullDamage),
            rootContexts: [context], rootLayerIDs: [content.rootLayerID])
        let requests = plan.resourceSummary.paintRequests
        print(
            "Panel plan", store.revision, "ops", plan.ops.count, "paints", requests.count,
            "new", metrics.registrationsCreated, "pending", pending.count)
        guard requests.count == (index == 0 ? 8 : 9), plan.ops.count == requests.count,
            store.resourceHost.paintContents.count == 9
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
        guard current.count == 9, handles.count == 3, handles.allSatisfy({ graphics.hasLayout($0) })
        else { return false }
        if before == 0 {
            guard metrics.layersCreated == 11, metrics.registrationsCreated == 9 else {
                return false
            }
            layerIDs = ids
            textHandles = handles
        } else {
            let changed = current.subtracting(registrations).count
            guard ids == layerIDs, handles == textHandles, metrics.layersCreated == 0,
                metrics.propertyUpdates == [2, 2, 2, 2, 2, 2, 0, 1][index],
                changed == [1, 1, 1, 1, 2, 0, 0, 2][index],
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
        planned = Prepared(
            binding: binding, plan: plan, paints: paints, revision: scene.revision,
            resourceRevision: stagedResourceRevision)
        return true
    }

    func record(_ index: Int, recorder: nucleus.skia.Recorder, on surface: nucleus.skia.Surface)
        -> Bool
    {
        let canvas = surface.getCanvas()
        guard canvas.isValid(), let planned, let manager, let upload,
            planned.revision == store.revision, recorded == nil
        else { return false }
        let plan = planned.plan
        let paints = planned.paints
        if index == 0 {
            accumulator = OutputAccumulator.create(
                recorder: recorder, outputId: target.outputId, width: Int32(target.pixelSize.width),
                height: Int32(target.pixelSize.height), range: .standard)
        }
        guard let accumulator else { return false }
        let requests = plan.resourceSummary.paintRequests
        let ids = Set(store.tree.layers.keys)
        producer.retainOnly(liveLayerIds: ids)
        imageLookups = 0
        let (images, shadows) = FrameTexturePass(recorder: recorder, producer: producer).resolve(
            summary: plan.resourceSummary, target: target, resolver: self,
            dependencies: { manager.dependencies(for: $0) },
            paintRange: { $0.needsExtendedRange ? .extended : .standard },
            resolvePaintEffect: { _ in nil })
        guard imageLookups == 1, shadows.isEmpty, images.count == requests.count else {
            return false
        }
        var replacements = 0
        for request in requests {
            let ref = request.reference
            guard let paint = paints[PaintContentHandle(raw: ref.handle.raw)],
                let image = images[ref], image.isValid(),
                let handle = producer.handle(
                    for: PaintCacheKey(
                        layerId: request.layerID, revision: ref.handle.raw,
                        imageDependencies: manager.dependencies(for: paint.imageDependencies),
                        width: image.width(), height: image.height()))
            else { return false }
            if let prior = textures.updateValue(handle, forKey: request.layerID), prior != handle {
                guard registry.resolve(.renderer(prior)) == nil else { return false }
                replacements += 1
            }
        }
        let stats = producer.drainStats()
        let damage = plan.prepareDamage(
            previous: previous, preservesContents: !accumulator.needsFullRedraw)
        var transparent = nucleus.skia.Color()
        transparent.a = 0
        let (drawn, backdrops) = accumulator.composite(
            plan: plan, damage: damage, background: transparent, textures: images, shadows: shadows)
        let overlay = accumulator.snapshotImage()
        guard overlay.isValid() else { return false }
        canvas.drawImage(
            overlay,
            .init(
                x: 0, y: 0, width: Float(target.pixelSize.width),
                height: Float(target.pixelSize.height)), 1)
        guard let bounds = damage.bounds, damage.full == [0, 4, 6].contains(index),
            damage.full
                || (bounds.width < target.pixelSize.width
                    && bounds.height < target.pixelSize.height)
        else { return false }
        print(
            "Panel repair", index, "full", damage.full, "width", bounds.width, "height",
            bounds.height)
        print(
            "Panel cache", index, "drawn", drawn, "repaint", stats.paintRepaint,
            "registered", registry.count, "partial", stats.paintPartialRepaint)
        let expected: [UInt64] = [8, 2, 1, 1, 2, 0, 1, 2]
        guard drawn == plan.ops.count, backdrops == 0, registry.count == requests.count,
            textures.count == registry.count,
            replacements == [0, 1, 1, 1, 2, 0, 1, 2][index],
            stats.paintRepaint == expected[index],
            stats.paintPartialRepaint == ([1, 3, 7].contains(index) ? 1 : 0)
        else { return false }
        if index == 4 {
            guard
                let badgeRequest = requests.first(where: {
                    paints[PaintContentHandle(raw: $0.reference.handle.raw)]?.imageDependencies == [
                        badge.image.id
                    ]
                }), badgeRequest.localDamage == RenderRect(x: 24, y: 0, w: 16, h: 8)
            else { return false }
        }
        recorded = Submission(
            serial: plan.frame.frameSerial,
            revision: planned.revision, resourceRevision: planned.resourceRevision,
            paints: paints, images: images,
            source: upload, overlay: overlay)
        return true
    }

    func accept(_ index: Int) -> Bool {
        guard let planned, let recorded, index == (retired + pending.count) % widths.count
        else { return false }
        previous = planned.plan.layerSnapshots
        outputs.acknowledge(
            planned.binding, treeRevision: planned.revision,
            lockGeneration: 0, resourceGeneration: planned.resourceRevision)
        pending.append(recorded)
        self.planned = nil
        self.recorded = nil
        // Inject a redundant notification with the next update outstanding.
        if index == 0 { loop.worker.signalRenderWork() }
        return true
    }

    func retire(_ index: Int) -> Bool {
        guard index == retired % widths.count, let first = pending.first,
            first.serial == UInt64(retired + 1), store.presentDirty,
            first.paints.count == (index == 0 ? 8 : 9), first.images.count == first.paints.count,
            first.source.isValid(), first.overlay.isValid(),
            pending.count == (index == widths.count - 1 ? 1 : 2)
        else { return false }
        pending.removeFirst()
        retired += 1
        // Two frames can share a tree revision across an image replacement.
        let current = manager?.outputRevision(target.outputId) == first.resourceRevision
        let finished =
            current && first.revision == store.revision && outputs.everyOutputShows(store.revision)
        guard finished == pending.isEmpty
        else { return false }
        if finished { store.markPresented() }
        return store.presentDirty == !pending.isEmpty
    }

    func releaseGeneration() -> Bool {
        let complete =
            planned == nil && recorded == nil && pending.isEmpty
            && retired == (generations + 1) * widths.count
        planned = nil
        recorded = nil
        pending.removeAll()
        accumulator = nil
        previous = nil
        outputs.detach(target.outputId)
        upload = nil
        let old = manager
        let revision = old?.outputRevision(target.outputId) ?? 0
        old?.evict(badge.image.id)
        let invalidated = (old?.outputRevision(target.outputId) ?? 0) > revision
        old?.shutdown()
        manager = nil
        producer.retainOnly(liveLayerIds: [])
        textures.removeAll()
        generations += 1
        print("Panel generation", generations, "remaining textures", registry.count)
        return complete && registry.count == 0 && producer.cachedTextureCount == 0
            && invalidated && old?.residency(for: badge.image.id) == .unknown
            && old?.totalFailureCount == 0 && old?.outputRevision(target.outputId) == 0
            && outputs.entries.isEmpty
    }

    func releaseSource() -> Bool {
        let images = store.resourceHost.images
        let id = badge.image.id
        images.release(id)
        return images.source(id) == nil && images.takeMutations() == [.evict(handle: id)]
    }
}

@main
struct Launch {
    @MainActor
    private static func drawPanel() -> Bool {
        guard verifyCancellation(Badge.source(reversed: false)) else { return false }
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
            let layers = try Layers.Context(commitSink: sink)
            let publisher = ViewLayerPublisher(context: layers)
            let ui = UIContext(services: services, runtimeHost: runtime)
            let panel = ui.construct { Panel(publisher: publisher, store: store) }
            witness = panel
            // The native host invokes each callback synchronously on this actor.
            let ok = ui.construct {
                graphics.drawD3D12(
                    .init { recorder, index in
                        do {
                            return try panel.prepare(Int(index), recorder: recorder)
                        } catch {
                            print("Publication failed", error)
                            return false
                        }
                    },
                    .init { recorder, surface, index in
                        panel.record(Int(index), recorder: recorder, on: surface)
                    },
                    .init { index in panel.accept(Int(index)) },
                    .init { index in panel.retire(Int(index)) },
                    .init { panel.releaseGeneration() })
            }
            guard ok, panel.generations == 2, panel.retired == 16, store.revision == 14,
                !store.presentDirty
            else {
                return false
            }
            guard panel.loop.verifyShutdown() else { return false }
            print("16 main actor updates on the window thread and pending task cancelled on quit")
            handles = panel.textHandles
            try publisher.invalidate()
            guard store.tree.layers.isEmpty, panel.releaseSource() else { return false }
        } catch {
            print("Publication failed", error)
            return false
        }
        guard witness == nil, resources.paintContents.count == 0 else { return false }
        for handle in handles {
            guard !graphics.hasLayout(handle) else { return false }
        }
        print("Retired 16 frames and released the tree, paint content and text layouts")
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
