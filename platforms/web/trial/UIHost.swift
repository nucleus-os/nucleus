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
import NucleusWebHost

@MainActor private var application: WebAppHost?

@MainActor @c(installWebHost)
public func installWebHost() -> Bool {
    guard application == nil else { return false }
    do {
        application = try WebAppHost.install {
            let text = TextSystem()
            precondition(SkiaTextLayoutBackend.install(in: text))
            return text
        }
        return true
    } catch {
        print("Browser host installation failed", error)
        return false
    }
}

@MainActor @c(webHostStarted)
public func webHostStarted() -> Bool { application?.started == true }

@MainActor @c(webEvent)
public func webEvent() { application?.receiveEvent() }
#endif
#if LANDSCAPE
import TrialBackdrop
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
    #if !WEB_APPLICATION
    let studio: StudioView
    #endif
    #if LANDSCAPE
    private let effect: nucleus.skia.RuntimeEffect
    private let effectID: UInt64
    private var fullscreen = false
    private var pointer = Point(x: -1, y: -1)
    #endif
    private var pressed = false
    #if WEB_APPLICATION
    var textures: [UInt64: nucleus.skia.Image] = [:]

    private func image(_ id: UInt64) -> nucleus.skia.Image? {
        if let texture = textures[id] { return texture }
        guard case .encoded(let bytes) = store.resourceHost.images.source(id)?.content else {
            return nil
        }
        let texture = uploadWebPNG(bytes.span)
        guard texture.isValid() else { return nil }
        textures[id] = texture
        return texture
    }
    #endif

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
        let registered = try Layers.RuntimeEffect.register(sksl: terrainSource, in: visual)
        effectID = registered.handle
        let source = Array(terrainSource.utf8)
        let compiled = nucleus.skia.makeRuntimeEffect(source.span)
        precondition(compiled.isValid(), "Failed to compile the terrain shader")
        effect = compiled
        #if os(Linux)
        let backend = "Skia CPU", names = ["Frame rate", "CPU render", "CPU present", "Surface"]
        #else
        let backend = "WebGPU", names = ["Frame rate", "CPU submit", "Queue wait", "GPU cache"]
        #endif
        (window, studio) = ui.construct {
            (
                Window(title: "Rendering lab", frame: frame),
                Landscape(effect: registered, backend: backend, counters: names)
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
        #if !WEB_APPLICATION
        studio = window.contentView as! StudioView
        #endif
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
        _ canvas: nucleus.skia.Canvas, raw: UnsafeMutableRawPointer, frame: Rect, time: UInt64
    ) throws -> Int32 {
        if window.frame != frame { window.setFrame(frame) }
        #if LANDSCAPE
        studio.report(counters)
        #endif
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
            rootContexts: [.init(raw: Layers.ContextID.root.rawValue)])
        guard !plan.ops.isEmpty else { return -2 }
        #if WEB_APPLICATION
        for change in store.resourceHost.images.takeMutations() {
            switch change {
            case .retry(let id), .replace(let id, _), .evict(let id): textures[id] = nil
            }
        }
        #endif
        var ops = plan.ops.makeIterator()
        while let op = ops.next() {
            #if LANDSCAPE
            if case .backdrop(let spec) = op {
                // The trial's clear glass material uses the UI-provided shape,
                // placement and opacity. Replace the paired black material fill
                // from RenderTransactionLowering with the view's gradient finish.
                guard spec.blendingMode == .withinWindow,
                    case .rrect(let rect, let radii) = spec.shape,
                    case .visualStyle(let style) = ops.next(),
                    style.dst == spec.region, style.backgroundColor == (0, 0, 0, 1),
                    style.borderWidths == (0, 0, 0, 0)
                else { return -6 }
                if spec.enabled && spec.alpha > 0 && studio.sigma > 0 {
                    unsafe trialBlur(raw, rect.0, rect.1, rect.2, rect.3, radii.0, studio.sigma)
                }
                continue
            }
            #endif
            guard case .textureQuad(let quad) = op, quad.role == .paint, let handle = quad.texture,
                let paint = store.resourceHost.paintContents.content(
                    PaintContentHandle(raw: handle.raw))
            else { return -3 }
            if quad.alpha == 0 { continue }
            guard quad.alpha == 1 else { return -7 }
            let dst = quad.unclippedPaintDestination ?? quad.dst
            let matrix: [Float] = [
                dst.w / paint.width, 0, dst.x, 0, dst.h / paint.height, dst.y, 0, 0, 1,
            ]
            unsafe canvas.save()
            if quad.unclippedPaintDestination != nil {
                var clip = nucleus.skia.RectF()
                clip.x = quad.dst.x
                clip.y = quad.dst.y
                clip.width = quad.dst.w
                clip.height = quad.dst.h
                unsafe canvas.clipRect(clip, false)
            }
            unsafe canvas.concat(matrix.span)
            unsafe PaintRasterizer.draw(
                commands: paint.commands, payload: paint.payload, onto: canvas,
                scaleX: 1, scaleY: 1,
                resolveImage: { id in
                    #if WEB_APPLICATION
                    return self.image(id)
                    #else
                    return nil
                    #endif
                },
                resolveEffect: { id in
                    #if LANDSCAPE
                    return id == self.effectID ? self.effect : nil
                    #else
                    return nil
                    #endif
                })
            unsafe canvas.restore()
        }
        _ = store.takeFrameDamage()
        #if LANDSCAPE
        let hit = studio.hitTest(pointer)
        let hover = hit is Control || hit is Lens
        defer { fullscreen = false }
        return (studio.selection << 3) | (hover ? 1 : 0) | (studio.playing ? 0 : 2)
            | (fullscreen ? 4 : 0)
        #elseif WEB_APPLICATION
        application?.publish()
        return 0
        #else
        return studio.selection
        #endif
    }
}

@MainActor private var host: TrialScene?

#if WEB_APPLICATION
@MainActor @c(releaseWebImages)
public func releaseWebImages() {
    host?.textures.removeAll()
}
#endif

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
    application?.detach()
    application = nil
    host = nil
    return 1
    #endif
}

// Both single-threaded hosts call on the main thread. The two canvas pointers
// belong to the current Skia surface and never escape this synchronous call.
@MainActor
@c(paintUI)
public func paintUI(
    _ target: UnsafeRawPointer, _ raw: UnsafeMutableRawPointer, _ width: Double, _ height: Double,
    _ milliseconds: Double, _ action: Int32, _ x: Double, _ y: Double
) -> Int32 {
    do {
        let frame = Rect(x: 0, y: 0, width: width, height: height)
        if host == nil { host = try TrialScene(frame: frame) }
        guard let host else { return -1 }
        let time = UInt64(milliseconds * 1_000_000)
        host.dispatch(action, x: x, y: y, time: time)
        let canvas = unsafe target.assumingMemoryBound(to: nucleus.skia.Canvas.self).pointee
        return try unsafe host.render(canvas, raw: raw, frame: frame, time: time)
    } catch {
        print("Scene failed", error)
        return -1
    }
}
