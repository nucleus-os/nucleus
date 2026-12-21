package import NucleusApp
internal import AppHostBundle
internal import NucleusDiagnostics
package import Layers
internal import RenderHost
package import RenderModel
internal import Renderer
internal import TextBackend
package import NucleusUI
package import NucleusPresentation
internal import NucleusRendering

/// A single embedded application survives replacement of its Android surface.
@MainActor
package final class AndroidApplication: PlatformAppHost {
    package let lifetime = ApplicationLifetime()
    private let resourceHost: SwiftResourceHost
    private let store: RetainedTreeStore
    private let hostBundle: NucleusAppHostBundle
    private let textSystem = TextSystem()
    private let wake: @Sendable () -> Void
    private var scene: WindowScene?
    private var dirty = true
    private var generation: Int64 = 0

    package init<A: App>(
        _ app: A.Type, resources: SwiftResourceHost, wake: @escaping @Sendable () -> Void
    ) throws {
        resourceHost = resources
        store = RetainedTreeStore(resourceHost: resources)
        store.publicationWake = wake
        hostBundle = NucleusAppHostBundle(resourceHost: resources)
        self.wake = wake
        guard SkiaTextLayoutBackend.install(in: textSystem) else {
            throw PlatformAppHostError.presentationFailed("Android text backend unavailable")
        }
        try NucleusAppRuntime.start(app, on: self)
    }

    package func makeContext(for request: ScenePresentationRequest)
        throws(PlatformAppHostError)
        -> Context
    {
        let sink = RenderCommitSink(
            store: store, resourceHost: resourceHost,
            runtimeHost: hostBundle.layersHost,
            requestFrame: { [weak self] in self?.requestFrame() })
        do {
            return try Context(commitSink: sink)
        } catch {
            throw .contextUnavailable(String(describing: error))
        }
    }

    package func makeServices(for request: ScenePresentationRequest) -> UIHostServices {
        let sceneID = request.id.rawValue
        return UIHostServices(
            textSystem: textSystem,
            pasteboard: Pasteboard(adapter: UnavailablePasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly,
            externalImages: nil,
            diagnosticSink: { diagnostic in
                NucleusLogger(subsystem: "android-host").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
    }

    private func requestFrame() {
        dirty = true
        wake()
    }

    package func present(_ scene: WindowScene, request: ScenePresentationRequest)
        throws(PlatformAppHostError)
    {
        guard self.scene == nil, let window = scene.windows.first else {
            throw .presentationFailed("Android requires one window")
        }
        self.scene = scene
        scene.setFrameRequestHandler { [weak self] in
            self?.requestFrame()
        }
        window.orderFront()
        scene.transition(to: .active)
        scene.makeKey(window)
    }

    package func run() {}

    package func close() { detach() }

    package func tearDownScenes() {
        guard let scene else { return }
        self.scene = nil
        try? scene.disconnect()
        scene.uiContext.imageRequests.shutdown()
        scene.uiContext.services.pasteboard.shutdown()
        hostBundle.layersHost.presentationCompletions.invalidate()
    }

    package func touch(action: Int32, x: Float, y: Float, time: Int64) {
        guard let scene, let window = scene.windows.first else { return }
        let location = scene.scenePoint(Point(x: Double(x), y: Double(y)), in: window)
        let type: EventType
        switch action {
        case 0: type = .pointerDown
        case 1: type = .pointerUp
        case 2: type = .pointerDragged
        case 3: type = .pointerCancelled
        default: return
        }
        scene.receiveInput(
            Event(
                type: type,
                location: location, timestampNanoseconds: UInt64(clamping: time)))
    }

    package func frame(
        _ target: FrameTarget, generation: Int64, width: Int32, height: Int32,
        settled: UInt64?
    ) throws -> ScenePublication? {
        guard let scene, let window = scene.windows.first else { return nil }
        if settled == store.revision && store.presentDirty { store.markPresented() }
        let output = AndroidVulkanPresenter.outputID
        if self.generation != generation {
            self.generation = generation
            let bounds = Rect(x: 0, y: 0, width: Double(width), height: Double(height))
            window.setFrame(bounds)
            window.setSurfaceAssociation(
                WindowSurfaceAssociation(
                    surfaceID: PresentationSurfaceID(rawValue: output),
                    transform: WindowSurfaceTransform(backingScaleFactor: BackingScaleFactor(1.0))))
            scene.displayBounds = bounds
            dirty = true
        }
        guard dirty else { return nil }
        dirty = false
        let result = try scene.runFrame(
            FrameTime(
                targetPresentationNanoseconds: target.presentationNanoseconds,
                deadlineNanoseconds: target.deadlineNanoseconds,
                refreshIntervalNanoseconds: target.refreshIntervalNanoseconds))
        let roots = result.published.visualContent.filter {
            $0.visible && $0.rootLayerID != 0
        }.map { $0.rootLayerID }
        if store.evaluateAnimations(atPresentationNs: target.presentationNanoseconds) {
            requestFrame()
        }
        // Presentation observers receive terminal outcomes through markPresented.
        _ = store.drainAnimationEvents()
        let publication = store.publishScene(
            rootContexts: [output: [.init(raw: scene.visualContext.id.rawValue)]],
            rootLayers: [output: roots])
        if publication == nil { dirty = true }
        return publication
    }
}
