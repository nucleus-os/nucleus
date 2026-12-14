import NucleusAppHostBundle
internal import NucleusFramePlanning
import NucleusLayers
import NucleusPresentation
import NucleusRenderHost
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import NucleusTextBackend
import NucleusUI
import NucleusWindowing

@MainActor
private final class BrowserScene {
    let store: RetainedTreeStore
    let scene: WindowScene
    let window: Window
    let studio: OrbitStudio
    private var pressed = false

    init(frame: Rect) throws {
        let resources = SwiftResourceHost()
        let bundle = NucleusAppHostBundle(resourceHost: resources)
        store = RetainedTreeStore(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        let visual = try NucleusLayers.Context(id: .root, commitSink: sink)
        let text = TextSystem()
        precondition(SkiaTextLayoutBackend.install(in: text))
        let services = UIHostServices(
            textSystem: text, pasteboard: Pasteboard(adapter: InMemoryPasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly, diagnosticSink: { print("UI host", $0) })
        let ui = UIContext(
            services: services, resourceHostHandle: resources.identity.rawValue,
            runtimeHost: bundle.layersHost)
        (window, studio) = ui.construct {
            (Window(title: "Orbit studio", frame: frame), OrbitStudio())
        }
        window.setContentView(studio)
        scene = WindowScene(windows: [window], uiContext: ui, visualContext: visual)
        scene.transition(to: .active)
        window.orderFront()
        window.makeKey()
    }

    func dispatch(_ action: Int32, x: Double, y: Double, time: UInt64) {
        if (10...17).contains(action.magnitude) {
            let keys: [PhysicalKey] = [
                .space, .return, .leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end,
            ]
            let index = Int(action.magnitude) - 10
            scene.receiveInput(
                Event(
                    type: action > 0 ? .keyDown : .keyUp,
                    timestampNanoseconds: time, keyCode: keys[index]))
            return
        }
        let type: EventType
        switch action {
        case 1: type = .pointerDown; pressed = true
        case 2: type = .pointerUp; pressed = false
        case 3: type = pressed ? .pointerDragged : .pointerMoved
        case 4: type = .pointerCancelled; pressed = false
        default: return
        }
        scene.receiveInput(
            Event(
                type: type, location: .init(x: x, y: y),
                timestampNanoseconds: time, activeButtons: pressed ? .left : [],
                pointerTool: .mouse, clickCount: 1))
    }

    func render(_ canvas: nucleus.skia.Canvas, frame: Rect, time: UInt64) throws -> Int32 {
        if window.frame != frame { window.setFrame(frame) }
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: time))
        _ = store.evaluateAnimations(atPresentationNs: time)
        let w = frame.size.width, h = frame.size.height
        let target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: 1,
                logicalRect: GlobalLogicalRect(width: w, height: h),
                pixelSize: OutputPixelSize(width: UInt32(w), height: UInt32(h)), fractionalScale: 1)
        )
        let plan = PresentationWalk.buildFramePlan(
            tree: store.snapshot(), target: target, frame: FrameInfo(outputId: 1),
            rootContexts: [.init(raw: NucleusLayers.ContextID.root.rawValue)])
        guard !plan.ops.isEmpty else { return -2 }
        for op in plan.ops {
            guard case .textureQuad(let quad) = op, quad.role == .paint, let handle = quad.texture,
                let paint = store.resourceHost.paintContents.content(
                    PaintContentHandle(raw: handle.raw))
            else { return -3 }
            let dst = quad.unclippedPaintDestination ?? quad.dst
            let matrix: [Float] = [
                dst.w / paint.width, 0, dst.x, 0, dst.h / paint.height, dst.y, 0, 0, 1,
            ]
            unsafe canvas.save()
            unsafe canvas.concat(matrix.span)
            unsafe PaintRasterizer.draw(
                commands: paint.commands, payload: paint.payload, onto: canvas,
                scaleX: 1, scaleY: 1, resolveImage: { _ in nil }, resolveEffect: { _ in nil })
            unsafe canvas.restore()
        }
        _ = store.takeFrameDamage()
        return studio.selection
    }
}

@MainActor private var browser: BrowserScene?

// The single-threaded host calls on the browser main thread. The canvas belongs to
// the current Graphite surface and never escapes this synchronous call.
@MainActor
@c(paintUI)
public func paintUI(
    _ target: UnsafeRawPointer, _ width: Double, _ height: Double,
    _ milliseconds: Double, _ action: Int32, _ x: Double, _ y: Double
) -> Int32 {
    do {
        let frame = Rect(x: 0, y: 0, width: width, height: height)
        if browser == nil { browser = try BrowserScene(frame: frame) }
        guard let browser else { return -1 }
        let time = UInt64(milliseconds * 1_000_000)
        browser.dispatch(action, x: x, y: y, time: time)
        let canvas = unsafe target.assumingMemoryBound(to: nucleus.skia.Canvas.self).pointee
        return try unsafe browser.render(canvas, frame: frame, time: time)
    } catch {
        print("Scene failed", error)
        return -1
    }
}
