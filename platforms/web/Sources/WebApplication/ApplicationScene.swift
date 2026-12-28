internal import FramePlanning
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
    let renderer: WindowRenderer

    init() throws {
        guard let application, application.ready, let active = application.scene,
            let window = active.windows.first
        else { throw PlatformAppHostError.presentationFailed("No active browser scene") }
        store = application.store
        scene = active
        self.window = window
        renderer = WindowRenderer(store: store, lent: externalImages)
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
        // Nothing but this turn draws, so what moves needs the next one.
        if store.evaluateAnimations(atPresentationNs: time) { scene.uiContext.requestFrame() }
        let outcome = renderer.draw(size, isOwed: isOwed)
        if outcome.rawValue >= 0 { application?.publish() }
        return outcome
    }
}

@MainActor private var host: ApplicationScene?

// Before the first frame there are no outstanding leases. Later frames
// use a single synchronous publisher between this check and uiFrame.
@MainActor @c(prepareUIFrame)
public func prepareUIFrame() -> Bool { host?.renderer.hasRoom() ?? true }

@MainActor @c(releaseWebImages)
public func releaseWebImages() {
    host?.renderer.deviceWasLost()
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
