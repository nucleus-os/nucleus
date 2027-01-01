// The render-execution bridge: the Swift side of the narrow render-runtime
// crossings the runtime drivers call to turn a committed client buffer into GPU
// content the compositor scene samples.
//
// The Swift `WlSurface` owns the per-surface render-state (the client surface id);
// these crossings are the *execution* it drives — the GPU upload + the client surface
// registry. The layer-content publish is NOT here: it goes Swift→Swift through
// the scene feeder to the author, which owns the surface→layer mapping.
// GPU operations call the typed `CompositorRenderService` directly. This bridge
// retains only compositor-owned output intersection, redraw, and screencopy
// parameter policy.

internal import CompositorServer
import CompositorServerTypes

@MainActor
enum RenderBridge {
    /// Ask for a frame on `outputId` (0 = every output) after something it may
    /// show changed. A frame that turns out to show nothing new does not
    /// present, and the reply to it paces the clients waiting for one.
    static func requestFrame(
        server: BitmeadowCompositorServer,
        outputId: UInt64,
        reason: RedrawReasons = .surfaceDamage
    ) {
        for display in server.layout.displays where outputId == 0 || display.id == outputId {
            display.requestRedraw(reason)
        }
    }

    /// Queue the outputs touched by a model window's current frame and, for a
    /// geometry transition, its previous frame. Including both rectangles clears
    /// the vacated pixels while avoiding an all-output redraw for moves, maps,
    /// unmaps, stacking changes, and Xwayland ConfigureNotify traffic.
    static func requestFrame(
        server: BitmeadowCompositorServer,
        forWindowID windowID: UInt64,
        includingPreviousRect previousRect: WindowRect? = nil,
        reason: RedrawReasons = .surfaceDamage
    ) {
        guard let window = server.window(id: windowID)
        else { return }
        let rects = [previousRect, window.frame]
            .compactMap { $0 }
        var outputIDs: Set<DisplayID> = []
        if let outputID = window.currentOutputID {
            outputIDs.insert(outputID)
        }
        for display in server.layout.displays
        where rects.contains(where: {
            intersects($0, display.logicalRect)
        }) {
            outputIDs.insert(display.id)
        }
        guard !outputIDs.isEmpty else { return }
        for outputID in outputIDs {
            requestFrame(server: server, outputId: outputID, reason: reason)
        }
    }

    private static func intersects(
        _ window: WindowRect,
        _ output: LogicalRect
    ) -> Bool {
        let right = window.x + Double(window.width)
        let bottom = window.y + Double(window.height)
        return window.x < output.maxX
            && right > output.x
            && window.y < output.maxY
            && bottom > output.y
    }

    /// The screencopy buffer params (shm format + dims + stride + DRM fourcc) for
    /// `outputId`, or nil if the output is unknown / has no pixel size yet. Derived
    /// from the Swift display layout's pixel size, advertising the default xrgb8888
    /// scanout format (capture converts at copy time if needed); the Swift render
    /// runtime owns scanout, so there is no separate display registry to consult.
    static func screencopyParams(
        server: BitmeadowCompositorServer,
        outputId: UInt64
    ) -> ScreencopyParams? {
        guard let display = server.layout.display(id: outputId) else { return nil }
        let width = display.pixelSize.width
        let height = display.pixelSize.height
        let stride = width.multipliedReportingOverflow(by: 4)
        guard width != 0,
            height != 0,
            Int32(exactly: width) != nil,
            Int32(exactly: height) != nil,
            !stride.overflow
        else { return nil }
        // wl_shm.format XRGB8888 = 1; DRM fourcc 'XR24' (0x34325258).
        return ScreencopyParams(
            shmFormat: 1, width: width, height: height,
            stride: stride.partialValue, drmFourcc: 0x3432_5258)
    }

}
