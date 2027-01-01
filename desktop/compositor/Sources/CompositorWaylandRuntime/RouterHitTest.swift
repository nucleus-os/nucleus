// Router-side pointer hit-testing against the authoritative Swift window model.
//
// The input feed calls `bitmeadow_runtime_hit_test` with a logical
// cursor position; this resolves which window — and which surface within that
// window's subsurface tree — is under the point, returning the surface's wire id
// (the same id space `bitmeadow_runtime_seat_*` delivery uses) plus surface-local
// coordinates, the owning window id + source, and (when the point lands on
// server-drawn chrome) the chrome region + resize edges. This is the single call
// that replaces the substrate `LayerHitTest` scene walk + per-window chrome
// classification, neither of which can see router-authored windows.
//
// Coordinate model: `sx`/`sy` are logical screen pixels. A window's frame is where
// the display's last presented frame shows it, widened by the resize-grab outset so the invisible
// resize border just outside the frame still claims the window. A window's popups come
// before all of it, inside its frame and out. Chrome wins at the
// frame boundary: a point is classified against `WindowFrameView` first, and only a
// `content` classification falls through to the client surface tree (the root
// surface fills the content area = frame inset by `chromeInsets`, less the margins
// its client declares around its window geometry; subsurfaces are
// positioned at parent-local `subsurfaceX/Y`, each accepting input over its
// `set_input_region` if set, else its committed content extent). A content point
// covered by no client surface falls through to the window below, matching the
// substrate scene walk.

internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowScene
internal import Layers

/// How far outside the frame edge the invisible resize-grab band reaches (the macOS
/// all-edge resize border). Mirrors the substrate `chrome_grab_outset`.
private let chromeGrabOutset: Double = 6

/// The result of a hit-test against the window model. Computed on the main actor;
/// the request boundary writes it into the caller's out-params off the isolated
/// closure (Swift 6 region isolation forbids writing through the borrowed pointers
/// inside the closure). The Swift input dispatch consumes it directly.
struct HitResult: Equatable {
    var surfaceId: UInt64 = 0
    var windowId: UInt64 = 0
    var windowSource: UInt32 = 0
    var chromeRegion: UInt32 = 0
    var chromeEdges: UInt32 = 0
    var localX: Double = 0
    var localY: Double = 0
}

/// Hit-test the window model at logical point (`sx`, `sy`), returning the topmost
/// client surface under the point (surfaceId 0 = over chrome / miss), the owning
/// window id + source, surface-local coordinates on a surface hit, and the chrome
/// region/edges on a chrome hit. The single Swift-native walk both the input
/// dispatch and the `bitmeadow_runtime_hit_test` crossing share.
@MainActor
final class RouterHitTester {
    let server: BitmeadowCompositorServer
    let compositor: WlCompositor
    private let gate: SessionLockGate

    init(server: BitmeadowCompositorServer, compositor: WlCompositor, gate: SessionLockGate) {
        self.server = server
        self.compositor = compositor
        self.gate = gate
    }

    /// What the displays show, which input goes by.
    var shown = ShownWindows()
    private var bindings: [UInt64: UInt64] = [:]

    func apply(_ bindings: [UInt64: UInt64]) {
        shown.apply(bindings, replacing: self.bindings)
        self.bindings = bindings
    }

    /// The windows at a point, front to back: those the display there shows, or
    /// the model's before its first frame.
    private func windows(sx: Double, sy: Double) -> [(window: Window, shown: ShownWindow)] {
        let display = server.layout.displays.first {
            let rect = $0.logicalRect
            return sx >= rect.x && sx < rect.x + rect.width && sy >= rect.y
                && sy < rect.y + rect.height
        }
        if let display, let shown = shown.windows(on: display.id) {
            return shown.compactMap { shown in
                server.windows.window(id: shown.id).map { ($0, shown) }
            }
        }
        let occluded = server.fullscreenOccludedWindowIDs()
        return server.windows.windowsFrontToBack.filter { !occluded.contains($0.id) }
            .map {
                ($0, ShownWindow(modelOf: $0, popups: compositor.popups(over: $0.surfaceObjectId)))
            }
    }

    func hitTest(sx: Double, sy: Double) -> HitResult {
        // A window takes input where it is seen, and only while it may: one
        // that closed, minimized or was locked away gets none, wherever a frame
        // still shows it.
        let locked = gate.isActive()
        for (window, shown) in windows(sx: sx, sy: sy) {
            guard window.surfaceObjectId != 0, window.eligibleForInput(),
                !locked || window.source == .lock
            else { continue }
            // Popups are above the window's content and chrome, and reach past
            // its frame.
            if let point = shown.contentPoint(sx: sx, sy: sy) {
                for popup in shown.popups.reversed() {
                    guard let surface = compositor.surface(id: popup.surfaceID),
                        let hit = hitTestSurfaceTree(
                            surface, localX: point.x - popup.origin.x,
                            localY: point.y - popup.origin.y)
                    else { continue }
                    return HitResult(
                        surfaceId: UInt64(hit.surfaceId), windowId: window.id,
                        windowSource: window.source.rawValue, localX: hit.localX,
                        localY: hit.localY)
                }
            }
            let frame = shown.place.frame
            let scale = shown.place.scale
            guard scale.x > 0, scale.y > 0 else { continue }
            let x = (sx - frame.x) / scale.x
            let y = (sy - frame.y) / scale.y
            // The frame claim is widened by the resize-grab outset so the band just
            // outside the edge is still classified (as a resize edge).
            guard x >= -chromeGrabOutset, x < frame.width + chromeGrabOutset,
                y >= -chromeGrabOutset, y < frame.height + chromeGrabOutset
            else { continue }

            // Chrome wins at the frame boundary: classify the frame-local point before
            // consulting the client surface tree.
            let chrome = window.frameView.classify(
                x: x, y: y, frameWidth: frame.width, frameHeight: frame.height)
            if chrome.region != .content {
                return HitResult(
                    windowId: window.id, windowSource: window.source.rawValue,
                    chromeRegion: chrome.region.rawValue, chromeEdges: chrome.edges.rawValue)
            }

            // Content: resolve to a client surface in the subsurface tree. A point over
            // the content area covered by no surface falls through to the window below
            // (matching the substrate scene walk).
            guard let root = compositor.surface(id: window.surfaceObjectId),
                let point = shown.surfacePoint(sx: sx, sy: sy)
            else { continue }
            if let hit = hitTestSurfaceTree(root, localX: point.x, localY: point.y) {
                return HitResult(
                    surfaceId: UInt64(hit.surfaceId), windowId: window.id,
                    windowSource: window.source.rawValue, localX: hit.localX, localY: hit.localY)
            }
        }
        return HitResult()
    }

    /// Where a point of the desktop lies in the surface `id`, on it or not; nil
    /// when no window shows that surface.
    func position(sx: Double, sy: Double, in id: UInt64) -> GeometryPoint? {
        guard var surface = compositor.surface(id: UInt32(truncatingIfNeeded: id)) else {
            return nil
        }
        var offset = GeometryPoint(x: 0, y: 0)
        while let parent = surface.subsurfaceParent {
            offset.x += Double(surface.subsurfaceX)
            offset.y += Double(surface.subsurfaceY)
            surface = parent
        }
        for (window, shown) in windows(sx: sx, sy: sy) {
            var point: GeometryPoint?
            if window.surfaceObjectId == surface.objectId {
                point = shown.surfacePoint(sx: sx, sy: sy)
            } else if let popup = shown.popups.first(where: { $0.surfaceID == surface.objectId }) {
                point = shown.contentPoint(sx: sx, sy: sy)
                offset.x += popup.origin.x
                offset.y += popup.origin.y
            }
            guard let point else { continue }
            return GeometryPoint(x: point.x - offset.x, y: point.y - offset.y)
        }
        return nil
    }
}

extension ShownWindow {
    /// `window` where its model has it.
    @MainActor init(modelOf window: Window, popups: [ShownPopup]) {
        let insets = window.chromeInsets
        let width = window.frame.width
        let height = window.frame.height
        self.init(
            id: window.id,
            place: PresentedPlace(
                frame: GeometryRect(
                    x: window.frame.x, y: window.frame.y, width: width, height: height)),
            contentWidth: max(1, width - insets.left - insets.right),
            contentHeight: max(1, height - insets.top - insets.bottom), insets: insets,
            contentOrigin: GeometryPoint(
                x: -window.contentOffsetInSlot.x, y: -window.contentOffsetInSlot.y),
            popups: popups)
    }
}

// The Swift input dispatch calls `RouterHitTester.hitTest` directly
// (InputDispatch.swift) and the popup-grab dismissal is
// Swift-direct. The walk + its surface-tree helpers run in-process.

/// Recursively resolve the topmost surface in `surface`'s subsurface tree that
/// accepts input at parent-local (`localX`, `localY`). Children stack above the
/// parent's own content, so they are tested topmost-first; the parent's content is
/// the fallthrough. Returns the hit surface's wire id and its surface-local point.
@MainActor
private func hitTestSurfaceTree(
    _ surface: WlSurface, localX: Double, localY: Double
) -> (surfaceId: UInt32, localX: Double, localY: Double)? {
    // `subsurfaceChildren` is bottom-to-top; iterate reversed for topmost-first.
    for child in surface.subsurfaceChildren.reversed() {
        let childX = localX - Double(child.subsurfaceX)
        let childY = localY - Double(child.subsurfaceY)
        if let hit = hitTestSurfaceTree(child, localX: childX, localY: childY) {
            return hit
        }
    }
    if surfaceAcceptsInput(surface, localX: localX, localY: localY) {
        return (surface.objectId, localX, localY)
    }
    return nil
}

/// A surface accepts input at a surface-local point if the point falls inside its
/// `set_input_region` (when set), else inside its committed content extent.
@MainActor
private func surfaceAcceptsInput(_ surface: WlSurface, localX: Double, localY: Double) -> Bool {
    if let region = surface.inputRegion {
        let scale = surface.clientScale
        return region.contains(x: localX * scale, y: localY * scale)
    }
    return localX >= 0 && localX < surface.committedLogicalWidth
        && localY >= 0 && localY < surface.committedLogicalHeight
}
