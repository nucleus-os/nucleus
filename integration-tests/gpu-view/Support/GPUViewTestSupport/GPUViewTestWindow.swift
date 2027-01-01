import GPUViewScenes
import BitmeadowGPUView
import BitmeadowGraphics
package import BitmeadowUI
package import RenderModel
import Testing

/// A platform's window renderer on a real GPU at twice the logical size.
@MainActor
package protocol GPUViewTestRenderer: AnyObject {
    /// The service a window of this renderer gives its views.
    var images: any ExternalImageService { get }
    var store: RetainedTreeStore { get }
    /// Attach output 1 at the configured size.
    func attachOutput()
    /// Compose the store's scene, wait for it, and return retired images.
    func capture() throws -> GPUViewTestPixels
    func shutDown()
}

/// BGRA bytes read back from a composed output.
package struct GPUViewTestPixels {
    let bytes: [UInt8]
    let width: Int

    let reusedPlan: Bool?
    let rebound: Int
    let candidates: Int
    let glyphs: UInt64
    let glyphMisses: UInt64
    let repainted: UInt64

    package init(
        bytes: [UInt8], width: Int, reusedPlan: Bool? = nil, glyphs: UInt64 = 0,
        glyphMisses: UInt64 = 0,
        repainted: UInt64 = 0, rebound: Int = 0, candidates: Int = 0
    ) {
        self.bytes = bytes
        self.width = width
        self.reusedPlan = reusedPlan
        self.rebound = rebound
        self.candidates = candidates
        self.glyphs = glyphs
        self.glyphMisses = glyphMisses
        self.repainted = repainted
    }

    func pixel(_ x: Int, _ y: Int) -> [UInt8] {
        let offset = (y * width + x) * 4
        return Array(bytes[offset..<(offset + 4)])
    }
}

private struct RejectedLayerTree: Error {}

/// A `GPUView` in a window whose frames a real renderer composes over blue.
@MainActor
final class GPUViewTestWindow {
    private let renderer: any GPUViewTestRenderer
    private let window: Window
    private let scene: WindowScene
    let view: GPUView<FillRenderer>

    private(set) var isAwake = false
    private(set) var opportunities = 0
    private(set) var submitted: [FillRenderer.Content] = []
    var supply: (Int) -> GPUViewUpdate<FillRenderer.Content>? = { _ in
        GPUViewUpdate(.red, continues: false)
    }
    private var now: UInt64 = 1_000_000_000
    /// The view's last composed frame.
    private var composition: (frame: ExternalLayerFrame, image: GPUViewTestPixels)?

    init(_ renderer: any GPUViewTestRenderer, shaders: GPUViewShaders = FillRenderer.shaders) {
        self.renderer = renderer
        let context = UIContext(
            services: UIHostServices(
                textSystem: TextSystem(), pasteboard: UIHostServices.inMemory().pasteboard,
                imageSourceResolver: .directResourcesOnly, requiresTextBackend: false,
                externalImages: renderer.images, diagnosticSink: { _ in }),
            runtimeHost: .inMemory())
        (view, window, scene) = Application.withUIContext(context) {
            let view = GPUView(shaders: shaders) { try FillRenderer(device: &$0) }
            view.frame = Rect(x: 4, y: 4, width: 24, height: 24)
            let root = View()
            root.frame = Rect(x: 0, y: 0, width: 32, height: 32)
            root.addSubview(view)
            let window = Window(title: "GPU view")
            window.setContentView(root)
            window.orderFront()
            window.setSurfaceAssociation(
                WindowSurfaceAssociation(
                    surfaceID: PresentationSurfaceID(rawValue: 1),
                    transform: WindowSurfaceTransform(
                        windowOriginInSurface: Point(x: 0, y: 0),
                        surfaceOriginInOutput: Point(x: 0, y: 0),
                        backingScaleFactor: BackingScaleFactor(2.0))))
            return (view, window, WindowScene(inMemoryWindows: [window]))
        }
        scene.setFrameRequestHandler { [weak self] in self?.isAwake = true }
        view.didSubmit = { [weak self] in self?.submitted.append($0) }
        view.update = { [weak self] _ in
            guard let self else { return nil }
            opportunities += 1
            return supply(opportunities)
        }
    }

    /// Release the view, then what it lent the window.
    isolated deinit {
        view.removeFromSuperview()
        renderer.shutDown()
    }

    func frame() throws {
        isAwake = false
        now += 16_000_000
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: now))
    }

    /// Run the frames the view asks for until it rests, composing each so the
    /// window returns its images, and give a worker time to prepare.
    func settle() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var resting = false
        while !resting {
            try #require(ContinuousClock.now < deadline, "the view never came to rest")
            if isAwake {
                try frame()
                if !submitted.isEmpty { _ = try compose() }
                continue
            }
            switch view.state {
            case .ready, .failed: resting = true
            case .waiting, .preparing: try await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    /// Composite the view's newest frame over blue and read it back.
    private func compose() throws -> GPUViewTestPixels {
        let viewport = try #require(view.subviews.first as? ExternalImageView)
        let surface = try #require(viewport.externalLayerFrame, "nothing was presented")
        // The renderer submits nothing for a scene that has not changed.
        if let composition, composition.frame == surface { return composition.image }
        var transaction = Transaction(contextId: compositorContextId)
        let content = ClientSurfaceID(raw: UInt32(surface.surfaceID))
        let size = view.bounds.size
        let bounds = Bounds(w: Float(size.width), h: Float(size.height))
        if composition != nil {
            var update = LayerPropertyUpdate(nodeId: 2)
            update.bounds = bounds
            update.content = .external(content)
            update.contentDamage = [RenderRect(x: 0, y: 0, w: bounds.w, h: bounds.h)]
            transaction.propertyUpdates = [update]
        } else {
            renderer.attachOutput()
            var backdrop = LayerCreated(
                nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 32, h: 32))
            backdrop.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 1, 1))
            var external = LayerCreated(
                nodeId: 2, kind: .container, position: Point2D(x: 4, y: 4),
                anchorPoint: Point2D(x: 0, y: 0), bounds: bounds)
            external.initialContent = .external(content)
            transaction.created = [backdrop, external]
            transaction.inserted = [
                LayerInserted(nodeId: 1, parentId: 0, index: 0),
                LayerInserted(nodeId: 2, parentId: 1, index: 0),
            ]
        }
        guard case .success = renderer.store.ingest(transaction) else { throw RejectedLayerTree() }
        let image = try renderer.capture()
        composition = (surface, image)
        return image
    }

    /// The BGRA bytes at a pixel of the composed window.
    func pixel(_ x: Int, _ y: Int) throws -> [UInt8] { try compose().pixel(x, y) }
}
