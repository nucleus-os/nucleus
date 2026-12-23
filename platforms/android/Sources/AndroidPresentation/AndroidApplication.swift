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
    private let filesDirectory: String?
    private let resourceHost: SwiftResourceHost
    private let store: RetainedTreeStore
    private let hostBundle: NucleusAppHostBundle
    private let textSystem = TextSystem()
    private let externalImages: AndroidExternalImages
    private let wake: @Sendable () -> Void
    private var scene: WindowScene?
    private var publishedRevision: UInt64?
    private var dirty = true
    private var generation: Int64 = 0

    package init(
        entry: @MainActor () -> Void, resources: SwiftResourceHost, images: AndroidImageStore,
        filesDirectory: String?,
        wake: @escaping @Sendable () -> Void
    ) throws {
        self.filesDirectory = filesDirectory
        resourceHost = resources
        externalImages = AndroidExternalImages(store: images)
        store = RetainedTreeStore(resourceHost: resources)
        store.publicationWake = wake
        hostBundle = NucleusAppHostBundle(resourceHost: resources)
        self.wake = wake
        guard SkiaTextLayoutBackend.install(in: textSystem) else {
            throw PlatformAppHostError.presentationFailed("Android text backend unavailable")
        }
        try NucleusAppRuntime.enter(on: self, entry)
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
        var services = UIHostServices(
            textSystem: textSystem,
            pasteboard: Pasteboard(adapter: UnavailablePasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly,
            externalImages: externalImages,
            diagnosticSink: { diagnostic in
                NucleusLogger(subsystem: "android-host").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
        services.filesDirectory = filesDirectory
        return services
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

    private var scale = 1.0
    private weak var editor: (any TextInputClient)?
    private var session: Int64 = 0

    package var content: View? { scene?.windows.first?.root }
    package var liveSnapshots: Int { store.snapshotUsage.revisions }

    package var focusedTextField: TextField? {
        scene?.keyWindow?.textInputContext.activeClient as? TextField
    }

    package var editorID: Int64 {
        let current = scene?.keyWindow?.textInputContext.activeClient
        if current !== editor {
            editor = current
            session += 1
        }
        return current == nil ? 0 : session
    }

    package func editText(_ id: Int64, _ text: String, _ composing: Bool) -> Bool {
        guard id != 0, editorID == id, let editor else { return false }
        if composing {
            editor.setMarkedText(text, selectedRange: nil)
        } else {
            editor.insertText(text)
        }
        return true
    }

    package func key(
        _ action: Int32, _ code: Int32, _ repeats: Int32, _ meta: Int32,
        _ unicode: Int32, _ time: Int64
    ) {
        guard let scene, action == 0 || action == 1 else { return }
        var flags: EventModifierFlags = []
        if meta & 1 != 0 { flags.insert(.shift) }
        if meta & 2 != 0 { flags.insert(.option) }
        if meta & 0x1000 != 0 { flags.insert(.control) }
        if meta & 0x10000 != 0 { flags.insert(.command) }
        let key: PhysicalKey
        switch code {
        case 19: key = .upArrow
        case 20: key = .downArrow
        case 21: key = .leftArrow
        case 22: key = .rightArrow
        case 29...54: key = PhysicalKey(rawValue: PhysicalKey.letterA.rawValue + UInt32(code - 29))
        case 61: key = .tab
        case 62: key = .space
        case 66: key = .return
        case 67: key = .delete
        case 111: key = .escape
        case 112: key = .forwardDelete
        default: key = .unknown
        }
        let characters = unicode >= 32 ? Unicode.Scalar(UInt32(unicode)).map { String($0) } : nil
        scene.receiveInput(
            Event(
                type: action == 0 ? .keyDown : .keyUp, modifierFlags: flags,
                timestampNanoseconds: UInt64(clamping: time), keyCode: key, characters: characters,
                isARepeat: repeats > 0))
    }

    package func trimMemory() {
        scene?.uiContext.handleMemoryPressure()
    }

    /// One sample of a finger, a pen or a mouse, with `MotionEvent`'s action
    /// and tool constants. Fingers are touches, each its own sequence; a pen
    /// and a mouse are pointers.
    package func touch(
        action: Int32, pointer: Int32, tool: Int32, x: Float, y: Float, pressure: Float,
        time: Int64
    ) {
        guard let scene, let window = scene.windows.first else { return }
        let location = scene.scenePoint(
            Point(x: Double(x) / scale, y: Double(y) / scale), in: window)
        let pointerTool: PointerTool =
            switch tool {
            case 2: .stylus
            case 3: .mouse
            case 4: .eraser
            default: .finger
            }
        let isTouch = pointerTool == .finger
        let type: EventType
        switch action {
        case 0, 5: type = isTouch ? .touchDown : .pointerDown
        case 1, 6: type = isTouch ? .touchUp : .pointerUp
        case 2: type = isTouch ? .touchMoved : .pointerDragged
        case 3: type = isTouch ? .touchCancelled : .pointerCancelled
        default: return
        }
        scene.receiveInput(
            Event(
                type: type,
                location: location, timestampNanoseconds: UInt64(clamping: time),
                sequenceID: isTouch
                    ? InputSequenceID(rawValue: UInt64(clamping: pointer)) : .primaryPointer,
                pressure: Double(pressure), pointerTool: pointerTool))
    }

    package func frame(
        _ target: FrameTarget, generation: Int64, width: Int32, height: Int32,
        scale: Double, insets: SceneInsets, settled: UInt64?
    ) throws -> ScenePublication? {
        guard let scene, let window = scene.windows.first else { return nil }
        if settled == store.revision && store.presentDirty { store.markPresented() }
        let output = AndroidVulkanPresenter.outputID
        if scene.insets != insets {
            scene.insets = insets
            dirty = true
        }
        if self.generation != generation || self.scale != scale {
            self.generation = generation
            self.scale = scale
            let bounds = Rect(
                x: 0, y: 0, width: Double(width) / scale, height: Double(height) / scale)
            window.setFrame(bounds)
            window.setSurfaceAssociation(
                WindowSurfaceAssociation(
                    surfaceID: PresentationSurfaceID(rawValue: output),
                    transform: WindowSurfaceTransform(backingScaleFactor: BackingScaleFactor(scale))
                ))
            scene.displayBounds = bounds
            dirty = true
        }
        // A retained animation can advance on the render looper while the
        // producer waits for its previous presentation. Real UI changes
        // always publish, including when the device is out of slots.
        if !dirty {
            guard let settled, settled == publishedRevision, store.hasActiveAnimations else {
                return nil
            }
            // Render samples own interpolation. Publish only a lifecycle
            // change, so an unchanged UI cannot crowd out its own reply.
            store.evaluateAnimations(atPresentationNs: target.presentationNanoseconds)
            guard !store.drainAnimationEvents().isEmpty else { return nil }
        }
        dirty = false
        let result = try scene.runFrame(
            FrameTime(
                targetPresentationNanoseconds: target.presentationNanoseconds,
                deadlineNanoseconds: target.deadlineNanoseconds,
                refreshIntervalNanoseconds: target.refreshIntervalNanoseconds))
        let roots = result.published.visualContent.filter {
            $0.visible && $0.rootLayerID != 0
        }.map { $0.rootLayerID }
        store.evaluateAnimations(atPresentationNs: target.presentationNanoseconds)
        // Presentation observers receive terminal outcomes through markPresented.
        _ = store.drainAnimationEvents()
        let publication = store.publishScene(
            rootContexts: [output: [.init(raw: scene.visualContext.id.rawValue)]],
            rootLayers: [output: roots])
        if let publication {
            publishedRevision = publication.scene.revision
        } else {
            dirty = true
        }
        return publication
    }
}
