internal import FramePlanning
internal import Layers
import NucleusApp
import NucleusGeometry
internal import NucleusGraphics
import NucleusPresentation
import NucleusUI
import NucleusWindowing
import RenderHost
internal import RenderModel
import WebHost

// The page's window, from its first frame until the application closes.
@MainActor
private final class ApplicationScene {
    let store: RetainedTreeStore
    let scene: WindowScene
    let window: Window
    #if NUCLEUS_WASM_PTHREADS
    var submitted: UInt64?
    #else
    let renderer = WindowRenderer()
    #endif

    init() throws {
        guard let application, application.ready, let active = application.scene,
            let window = active.windows.first
        else { throw PlatformAppHostError.presentationFailed("No active browser scene") }
        store = application.store
        scene = active
        self.window = window
    }

    func draw(_ size: OutputTargetMetadata, isOwed: Bool, time: UInt64) throws
        -> WindowRenderer.Outcome
    {
        let frame = Rect(
            x: 0, y: 0, width: size.logicalRect.width, height: size.logicalRect.height)
        if window.frame != frame { window.setFrame(frame) }
        // The canvas is the window's one surface.
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: 1),
                transform: WindowSurfaceTransform(
                    windowOriginInSurface: .zero, surfaceOriginInOutput: .zero,
                    backingScaleFactor: BackingScaleFactor(Float(size.fractionalScale)))))
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: time))
        #if NUCLEUS_WASM_PTHREADS
        // The publisher starts and retires animations. The drawing owner
        // samples the intervening frames without reentering the UI.
        store.prepareFrame(atPresentationNs: time)
        #else
        if store.evaluateAnimations(atPresentationNs: time) { scene.uiContext.requestFrame() }
        #endif
        guard
            let publication = store.publishScene(
                rootContexts: [1: [.init(raw: Layers.ContextID.root.rawValue)]])
        else { preconditionFailure("Another publisher consumed the browser frame credit") }
        #if NUCLEUS_WASM_PTHREADS
        let outcome = publishWorkerFrame(
            publication, ticket: ticket + 1, size: size, isOwed: isOwed,
            resources: store.resourceHost, images: externalImages,
            nextEnd: store.nextAnimationEndNanoseconds)
        if outcome == .drawn {
            ticket += 1
            submitted = store.revision
        }
        #else
        let outcome = renderer.draw(
            size, isOwed: isOwed, publication: publication, resources: store.resourceHost,
            generations: externalImages.generations, next: externalImages.nextGeneration,
            image: externalImages.image)
        if outcome.rawValue >= 0, renderer.shows(store.revision) { store.markPresented() }
        #endif
        if outcome.rawValue >= 0 { application?.publish() }
        return outcome
    }
}

@MainActor private var host: ApplicationScene?

#if NUCLEUS_WASM_PTHREADS
// A surface can change without changing the scene revision. Number the
// handoffs independently, across replacement windows as well as canvases.
@MainActor private var ticket: UInt64 = 0

@MainActor @c(submittedUIFrame)
func submittedUIFrame() -> UInt64 { ticket }

// The document only acknowledges the revision it handed out. A newer
// edit must retain its damage, even when the previous frame succeeded.
@MainActor @c(completeUIFrame)
func completeUIFrame(_ completed: UInt64, _ accepted: Bool) -> Bool {
    guard completed == ticket, let host, let submitted = host.submitted else { return false }
    if accepted && submitted == host.store.revision { host.store.markPresented() }
    host.submitted = nil
    _ = host.store.reclaimSnapshots()
    return true
}
#endif

// Before the first frame there are no outstanding leases. Later frames
// use a single synchronous publisher between this check and uiFrame.
@MainActor @c(prepareUIFrame)
public func prepareUIFrame() -> Bool {
    guard let host else { return true }
    #if NUCLEUS_WASM_PTHREADS
    guard host.submitted == nil else { return false }
    #endif
    if host.store.canPublish() { return true }
    #if !NUCLEUS_WASM_PTHREADS
    if host.store.snapshotUsage.pending == 0 { host.renderer.dropBaseline() }
    #endif
    return false
}

@MainActor @c(releaseWebImages)
public func releaseWebImages() {
    #if !NUCLEUS_WASM_PTHREADS
    host?.renderer.deviceWasLost()
    #endif
    externalImages.deviceWasLost()
}

@MainActor @c(closeUI)
public func closeUI() -> Int32 {
    detachApplication()
    host = nil
    return 1
}

// Shows the window on a canvas of `width` by `height` points, whose texture is
// asked for only once there is something to draw into it. `isOwed` says that the
// canvas was cleared. Document events arrive through webEvent independently.
@MainActor @c(uiFrame)
public func uiFrame(
    _ width: Double, _ height: Double, _ scale: Double, _ pixelWidth: UInt32,
    _ pixelHeight: UInt32, _ isOwed: Bool, _ milliseconds: Double
) -> Int32 {
    do {
        if host == nil { host = try ApplicationScene() }
        guard let host else { return -1 }
        let size = OutputTargetMetadata(
            outputId: 1, logicalRect: GlobalLogicalRect(width: width, height: height),
            pixelSize: OutputPixelSize(width: pixelWidth, height: pixelHeight),
            fractionalScale: scale)
        return try host.draw(size, isOwed: isOwed, time: UInt64(milliseconds * 1_000_000))
            .rawValue
    } catch {
        print("Scene failed", error)
        return -1
    }
}
