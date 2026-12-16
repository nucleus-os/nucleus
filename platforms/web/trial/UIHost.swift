import AppHostBundle
internal import FramePlanning
import Layers
import NucleusPresentation
import RenderHost
import RenderModel
import SkiaGraphiteBridge
import TextBackend
import NucleusUI
import NucleusWindowing
#if !LANDSCAPE
import NucleusApp
import WebHost
#endif
#if LANDSCAPE
private typealias StudioView = Landscape
@MainActor private var counters = ["0 fps", "0.0 ms", "0.0 ms", "0 MB"]
@MainActor @c(reportUI)
public func reportUI(_ fps: Double, _ cpu: Double, _ wait: Double, _ cache: Double) {
    func ms(_ value: Double) -> String { "\(Int(value)).\(Int(value*10)%10) ms" }
    counters = ["\(Int(fps.rounded())) fps", ms(cpu), ms(wait), "\(Int(cache)) MB"]
}
#endif

@MainActor
private final class TrialScene {
    let store: RetainedTreeStore
    let scene: WindowScene
    let window: Window
    let studio: StudioView
    let painter = RetainedPaint()
    #if LANDSCAPE
    private var fullscreen = false
    private var pointer = Point(x: -1, y: -1)
    #endif
    private var pressed = false

    init(frame: Rect) throws {
        #if LANDSCAPE
        let resources = SwiftResourceHost()
        let bundle = NucleusAppHostBundle(resourceHost: resources)
        store = RetainedTreeStore(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        let visual = try Layers.Context(id: .root, commitSink: sink)
        let text = TextSystem()
        precondition(SkiaTextLayoutBackend.install(in: text))
        let services = UIHostServices(
            textSystem: text, pasteboard: Pasteboard(adapter: InMemoryPasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly, diagnosticSink: { print("UI host", $0) })
        let ui = UIContext(
            services: services, resourceHostHandle: resources.identity.rawValue,
            runtimeHost: bundle.layersHost)
        #if os(Linux)
        let backend = "Skia CPU", names = ["Frame rate", "CPU render", "CPU present", "Surface"]
        #else
        let backend = "WebGPU", names = ["Frame rate", "CPU submit", "Queue wait", "GPU cache"]
        #endif
        (window, studio) = ui.construct {
            (
                Window(title: "Rendering lab", frame: frame),
                Landscape(effect: terrainSource, backend: backend, counters: names)
            )
        }
        window.setContentView(studio)
        scene = WindowScene(windows: [window], uiContext: ui, visualContext: visual)
        studio.fullscreen = { [weak self] in self?.fullscreen = true }
        scene.transition(to: .active)
        window.orderFront()
        window.makeKey()
        #else
        guard let application, application.ready, let active = application.scene else {
            throw PlatformAppHostError.presentationFailed("No active browser scene")
        }
        store = application.store
        scene = active
        window = scene.windows[0]
        studio = window.contentView as! StudioView
        #endif
    }

    func dispatch(_ action: Int32, x: Double, y: Double, time: UInt64) {
        #if LANDSCAPE
        if (10...15).contains(action) {
            let key: [PhysicalKey] = [
                .space, .leftArrow, .rightArrow, .letterG, .letterR, .letterF,
            ]
            _ = studio.handleEvent(
                Event(type: .keyDown, timestampNanoseconds: time, keyCode: key[Int(action) - 10]))
            return
        }
        if action != 0 { pointer = Point(x: x, y: y) }
        #endif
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

    func render(
        _ canvas: nucleus.skia.Canvas, frame: Rect, time: UInt64
    ) throws -> Int32 {
        if window.frame != frame { window.setFrame(frame) }
        #if LANDSCAPE
        studio.report(counters)
        #endif
        let result = try unsafe painter.render(
            scene: scene, store: store, frame: frame, time: time, onto: canvas,
            prepareImages: {},
            resolveImage: { _ in nil })
        guard result == 0 else { return result }
        #if LANDSCAPE
        let hit = studio.hitTest(pointer)
        let hover = hit is Control || hit is Lens
        defer { fullscreen = false }
        return (studio.selection << 3) | (hover ? 1 : 0) | (studio.playing ? 0 : 2)
            | (fullscreen ? 4 : 0)
        #else
        return studio.selection
        #endif
    }
}

@MainActor private var host: TrialScene?

// Disconnect only at terminal detach. Device replacement retains the scene.
@MainActor
@c(closeUI)
public func closeUI() -> Int32 {
    #if LANDSCAPE
    do {
        try host?.scene.disconnect()
        host = nil
        return 1
    } catch {
        print("Scene teardown failed", error)
        return 0
    }
    #else
    detachApplication()
    host = nil
    return 1
    #endif
}

// Both single-threaded hosts call on the main thread. The canvas belongs to the current Skia surface and never escapes this synchronous call.
@MainActor
@c(paintUI)
public func paintUI(
    _ target: UnsafeRawPointer, _ width: Double, _ height: Double,
    _ milliseconds: Double, _ action: Int32, _ x: Double, _ y: Double
) -> Int32 {
    do {
        let frame = Rect(x: 0, y: 0, width: width, height: height)
        if host == nil { host = try TrialScene(frame: frame) }
        guard let host else { return -1 }
        let time = UInt64(milliseconds * 1_000_000)
        host.dispatch(action, x: x, y: y, time: time)
        let canvas = unsafe target.assumingMemoryBound(to: nucleus.skia.Canvas.self).pointee
        return try unsafe host.render(canvas, frame: frame, time: time)
    } catch {
        print("Scene failed", error)
        return -1
    }
}
