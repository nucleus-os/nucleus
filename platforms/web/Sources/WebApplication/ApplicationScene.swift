import NucleusApp
import NucleusUI
import NucleusWindowing
import RenderHost
import RenderModel
import SkiaGraphiteBridge
import WebImages
import WebHost

// The scene outlives individual Graphite devices. Only decoded images
// belong to a device generation.
@MainActor
private final class ApplicationScene {
    let store: RetainedTreeStore
    let scene: WindowScene
    let window: Window
    let painter = RetainedPaint()
    var textures: [UInt64: nucleus.skia.Image] = [:]

    private func image(_ id: UInt64, source: ImageSource?) -> nucleus.skia.Image? {
        if let texture = textures[id] { return texture }
        guard case .encoded(let bytes) = source?.content else {
            return nil
        }
        let texture = decodeWebPNG(bytes.span)
        guard texture.isValid() else { return nil }
        textures[id] = texture
        return texture
    }

    init() throws {
        guard let application, application.ready, let active = application.scene,
            let window = active.windows.first
        else { throw PlatformAppHostError.presentationFailed("No active browser scene") }
        store = application.store
        scene = active
        self.window = window
    }

    func render(_ canvas: nucleus.skia.Canvas, frame: Rect, scale: Double, time: UInt64) throws
        -> Int32
    {
        if window.frame != frame { window.setFrame(frame) }
        // The canvas is the window's one surface.
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: 1),
                transform: WindowSurfaceTransform(
                    windowOriginInSurface: .zero, surfaceOriginInOutput: .zero,
                    backingScaleFactor: BackingScaleFactor(Float(scale)))))
        let result = try unsafe painter.render(
            scene: scene, store: store, frame: frame, time: time, onto: canvas,
            prepareImages: {
                for change in self.store.resourceHost.images.takeMutations() {
                    switch change {
                    case .retry(let id), .replace(let id, _), .evict(let id):
                        self.textures[id] = nil
                    }
                }
            },
            resolveImage: { self.image($0, source: $1) },
            resolveSurface: { externalImages.image($0) })
        if result == 0 { application?.publish() }
        return result
    }
}

@MainActor private var host: ApplicationScene?

// Before the first frame there are no outstanding leases. Later frames
// use a single synchronous publisher between this check and paintUI.
@MainActor @c(prepareUIFrame)
public func prepareUIFrame() -> Bool {
    guard let host else { return true }
    if host.store.canPublish() { return true }
    if host.store.snapshotUsage.pending == 0 { host.painter.reset() }
    return false
}

@MainActor @c(releaseWebImages)
public func releaseWebImages() {
    host?.textures.removeAll()
    host?.painter.reset()
    externalImages.deviceWasLost()
}

@MainActor @c(closeUI)
public func closeUI() -> Int32 {
    detachApplication()
    host = nil
    return 1
}

// WebFrame owns the canvas for this call. Document events arrive through
// webEvent independently of frame submission.
@MainActor @c(paintUI)
public func paintUI(
    _ target: UnsafeRawPointer, _ width: Double, _ height: Double, _ milliseconds: Double,
    _ scale: Double
) -> Int32 {
    do {
        let frame = Rect(x: 0, y: 0, width: width, height: height)
        if host == nil { host = try ApplicationScene() }
        guard let host else { return -1 }
        let canvas = unsafe target.assumingMemoryBound(to: nucleus.skia.Canvas.self).pointee
        return try unsafe host.render(
            canvas, frame: frame, scale: scale, time: UInt64(milliseconds * 1_000_000))
    } catch {
        print("Scene failed", error)
        return -1
    }
}
