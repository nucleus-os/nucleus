internal import CompositorDisplayPlanning
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowScene
internal import OrderedCollections
internal import Layers

/// Where a frame shows one window, so that input lands on what a person sees.
struct ShownWindow: Equatable {
    let id: WindowID
    /// Its frame, eased and scaled as drawn.
    var place: PresentedPlace
    /// The size its client's content was laid out for, which the frame
    /// stretches while it eases.
    let contentWidth: Double
    let contentHeight: Double
    let insets: CompositorServer.WindowEdgeInsets
    /// Where the content starts in its client's surface, past the margins the
    /// client draws its own shadow in.
    let contentOrigin: GeometryPoint
    /// The popups over it, back to front.
    let popups: [ShownPopup]

    /// The point of the window's content area that shows at a point of the
    /// desktop, on it or not; nil while the window is scaled to nothing. A
    /// popup keeps its size here while the window's content stretches.
    func contentPoint(sx: Double, sy: Double) -> GeometryPoint? {
        guard place.scale.x > 0, place.scale.y > 0 else { return nil }
        return GeometryPoint(
            x: (sx - place.frame.x) / place.scale.x - insets.left,
            y: (sy - place.frame.y) / place.scale.y - insets.top)
    }

    /// The point of the client's surface that shows at a point of the desktop;
    /// nil while the window is scaled to nothing.
    func surfacePoint(sx: Double, sy: Double) -> GeometryPoint? {
        guard let point = contentPoint(sx: sx, sy: sy) else { return nil }
        let width = max(1, place.frame.width - insets.left - insets.right)
        let height = max(1, place.frame.height - insets.top - insets.bottom)
        return GeometryPoint(
            x: point.x * contentWidth / width + contentOrigin.x,
            y: point.y * contentHeight / height + contentOrigin.y)
    }
}

/// Where a frame shows a popup's surface from the corner of its window's
/// content area.
struct ShownPopup: Equatable {
    let surfaceID: UInt32
    let origin: GeometryPoint
}

/// The windows each display shows, by the last frame that reached the screen.
///
/// A frame is latched, submitted and presented under one identity, so a late
/// flip confirms what it shows and nothing newer.
struct ShownWindows {
    /// Front to back, by output.
    private var shown: [UInt64: [ShownWindow]] = [:]
    private var submitted: OrderedDictionary<DisplaySubmissionID, [ShownWindow]> = [:]
    private var bindings: [UInt64: UInt64]?

    /// What `outputID` shows, or nil before its first frame.
    func windows(on outputID: UInt64) -> [ShownWindow]? { shown[outputID] }

    mutating func submit(_ windows: [ShownWindow], as key: DisplaySubmissionID) {
        guard bindings == nil || bindings?[key.outputID] == key.outputGeneration else { return }
        submitted[key] = windows
    }

    /// The frame is on screen. Returns whether any window's place changed.
    mutating func present(_ key: DisplaySubmissionID) -> Bool {
        guard let windows = submitted.removeValue(forKey: key) else { return false }
        return show(windows, on: key.outputID)
    }

    mutating func discard(_ key: DisplaySubmissionID) { submitted[key] = nil }

    /// A frame would have shown what the output's last one does. That one can
    /// still be on its way.
    mutating func unchanged(_ windows: [ShownWindow], on outputID: UInt64) -> Bool {
        if let key = submitted.keys.last(where: { $0.outputID == outputID }) {
            submitted[key] = windows
            return false
        }
        return show(windows, on: outputID)
    }

    /// Forget the outputs whose binding is no longer the one in `bindings`:
    /// they show nothing until a frame of the new one does.
    mutating func apply(_ bindings: [UInt64: UInt64], replacing old: [UInt64: UInt64]) {
        self.bindings = bindings
        shown = shown.filter { bindings[$0.key] != nil && bindings[$0.key] == old[$0.key] }
        submitted = submitted.filter { bindings[$0.key.outputID] == $0.key.outputGeneration }
    }

    private mutating func show(_ windows: [ShownWindow], on outputID: UInt64) -> Bool {
        guard shown[outputID] != windows else { return false }
        shown[outputID] = windows
        return true
    }
}
