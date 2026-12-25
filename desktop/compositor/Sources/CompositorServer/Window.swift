internal import struct CompositorServerTypes.WireChromeInsets

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif

package enum WindowSource: UInt32, Sendable {
    case xdg = 1
    case xwayland = 2
    case layerShell = 3
    /// An ext-session-lock surface: an output-sized, compositor-positioned
    /// surface shown only while the session is locked. Excluded from normal
    /// window management (not tiled, not in workspaces, not in the taskbar);
    /// the lock presentation/input gate composites and routes input to it.
    case lock = 4
}

/// A window's frame in points. A Wayland client's is a whole number of them
/// in size; an X client's is a whole number of X pixels.
package struct WindowRect: Sendable, Equatable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(x: Double = 0, y: Double = 0, width: Double = 1, height: Double = 1) {
        self.x = x
        self.y = y
        self.width = max(1, width)
        self.height = max(1, height)
    }
}

package enum FullscreenTarget: Sendable, Equatable {
    case automatic
    case output(DisplayID)
}

package struct WindowPendingConfigure: Sendable, Equatable {
    package var serial: UInt32
    package var rect: WindowRect
    package var activeMaximized: Bool
    package var activeFullscreen: Bool
    package var resizing: Bool
    package var specialOutputID: DisplayID?

    package init(
        serial: UInt32,
        rect: WindowRect,
        activeMaximized: Bool,
        activeFullscreen: Bool,
        resizing: Bool,
        specialOutputID: DisplayID?
    ) {
        self.serial = serial
        self.rect = rect
        self.activeMaximized = activeMaximized
        self.activeFullscreen = activeFullscreen
        self.resizing = resizing
        self.specialOutputID = specialOutputID
    }
}

package struct WindowProtocolState: Sendable {
    package private(set) var pendingConfigures: [WindowPendingConfigure] = []

    package init() {}

    package var latest: WindowPendingConfigure? { pendingConfigures.last }
    package var hasPending: Bool { !pendingConfigures.isEmpty }

    package mutating func queueConfigure(_ configure: WindowPendingConfigure) {
        pendingConfigures.append(configure)
    }

    package func configure(forAckSerial ackedSerial: UInt32) -> WindowPendingConfigure? {
        pendingConfigures.first { $0.serial == ackedSerial }
    }

    package mutating func consumeAcked(_ ackedSerial: UInt32) -> WindowPendingConfigure? {
        // The wire serial identifies an issued record. Its position, not
        // its numeric value, determines the consumed prefix across wrap.
        guard let index = pendingConfigures.firstIndex(where: { $0.serial == ackedSerial }) else {
            return nil
        }
        let applied = pendingConfigures[index]
        pendingConfigures.removeFirst(index + 1)
        return applied
    }

    package mutating func mutatePendingConfigures(_ body: (inout WindowPendingConfigure) -> Void) {
        for index in pendingConfigures.indices {
            body(&pendingConfigures[index])
        }
    }
}

package struct RenderSize: Sendable, Equatable {
    package var w: Double
    package var h: Double

    package init(w: Double, h: Double) {
        self.w = w
        self.h = h
    }
}

package struct TileEdges: Sendable, Equatable {
    package var left: Bool = false
    package var right: Bool = false
    package var top: Bool = false
    package var bottom: Bool = false

    package init(left: Bool = false, right: Bool = false, top: Bool = false, bottom: Bool = false) {
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }
}

/// The client content's offset within the window slot — the negated xdg
/// window-geometry origin. GTK/Chrome wrap the visible window in invisible
/// buffer margins (even under server decorations); shifting the backing by this
/// aligns the visible geometry sub-rect with the content viewport. Zero when the
/// whole buffer is the content.
package struct WindowContentOffset: Sendable, Equatable {
    package var x: Double
    package var y: Double

    package init(x: Double = 0, y: Double = 0) {
        self.x = x
        self.y = y
    }
}

/// A rectangle local to a shell surface, where a taskbar shows a window.
package struct WindowIconRectangle: Sendable, Equatable {
    package var surfaceObjectId: UInt32
    package var x: Int32
    package var y: Int32
    package var width: Int32
    package var height: Int32

    package init(surfaceObjectId: UInt32, x: Int32, y: Int32, width: Int32, height: Int32) {
        self.surfaceObjectId = surfaceObjectId
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// How a change of a window's frame reaches the screen.
package enum WindowFrameMotion: Sendable, Equatable {
    /// The window shows its new frame at once, ending any motion in flight.
    case immediate
    /// The window eases to its new frame with the tiling spring.
    case animated
    /// Eased when the window is already moving, so a motion in flight is
    /// retargeted rather than cut; otherwise shown at once.
    case follow
}

@MainActor
package final class Window {
    package let id: WindowID
    package var source: WindowSource
    /// The compositor-stable identity of the window's backing `wl_surface` on the
    /// live Wayland router (0 when unlinked). Wire object ids are client-scoped;
    /// `WlCompositor` resolves collisions before this value reaches the model. This
    /// is the single home for surface→window identity: the router driver sets it
    /// when the role is created, and focus/scene/activation resolve a `Window` back
    /// to its surface through it.
    package var surfaceObjectId: UInt32 = 0 {
        didSet {
            if surfaceObjectId != oldValue { onSurfaceObjectIdChange?(self, oldValue) }
        }
    }
    /// Installed by `WindowList` when the window is added, so the list's
    /// `surfaceObjectId -> Window` index self-maintains when the id is (re)assigned
    /// after creation. `(window, oldValue)`. Nil for a detached window.
    package var onSurfaceObjectIdChange: ((Window, UInt32) -> Void)?
    /// Records a coarse `windowChanged` for the observation stream when a
    /// projected-relevant field changes. Installed by the model at creation; nil
    /// for a detached window. The model coalesces and dispatches per iteration.
    package var changeRecorder: ((DesktopChange) -> Void)?
    /// Called when the window maps or unmaps, reaches another output or
    /// changes whether it is an application's: everything that decides its
    /// workspace. Installed by the model at creation, nil for a detached window.
    package var onPlacementChange: ((Window) -> Void)?
    /// Human-readable title and application identity, normalized across sources:
    /// an xdg toplevel's `set_title`/`set_app_id`, or an Xwayland window's
    /// `_NET_WM_NAME` / `WM_CLASS` class. The single home for window metadata —
    /// the foreign-toplevel projection and native-command identity matching read
    /// these, not the per-source role objects.
    package var title: String = "" {
        didSet { if title != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var appId: String = "" {
        didSet { if appId != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var mapped: Bool = false {
        didSet {
            guard mapped != oldValue else { return }
            changeRecorder?(.windowChanged(id))
            onPlacementChange?(self)
        }
    }
    package var protocolState: WindowProtocolState = .init()
    /// The window's frame: the outer rectangle, chrome included. Its origin
    /// is the window manager's placement and its size the client's committed
    /// content plus chrome. Input, stacking, placement, output membership,
    /// and the window manager all read it; what the compositor has asked a
    /// client for lives only in the client's configure queue.
    package private(set) var frame = WindowRect()
    /// How the last frame change reaches the screen, until the scene takes it.
    package private(set) var frameMotion: WindowFrameMotion?
    package var requestedMaximized: Bool = false
    package var requestedFullscreen: Bool = false
    package var fullscreenTarget: FullscreenTarget = .automatic
    package var preferredOutputID: DisplayID?
    package var currentOutputID: DisplayID? {
        didSet {
            guard currentOutputID != oldValue else { return }
            changeRecorder?(.windowChanged(id))
            onPlacementChange?(self)
        }
    }
    package var specialOutputID: DisplayID?
    package var activeMaximized: Bool = false {
        didSet { if activeMaximized != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var activeFullscreen: Bool = false {
        didSet { if activeFullscreen != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var managedAppWindow: Bool = true {
        didSet { if managedAppWindow != oldValue { onPlacementChange?(self) } }
    }
    /// What an X client's drag carries under the pointer, which is over the
    /// window behind it.
    package var isDragIcon = false
    // Window visibility. `minimized` is driven by an explicit minimize request;
    // `spaceHidden` by workspace (space) activation. Both default to visible.
    package var minimized: Bool = false {
        didSet { if minimized != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var spaceHidden: Bool = false {
        didSet { if spaceHidden != oldValue { changeRecorder?(.windowChanged(id)) } }
    }
    package var wantsKeyboardFocus: Bool = true
    package var committedLogicalSize: RenderSize = RenderSize(w: 1, h: 1)
    /// The client content's offset within the slot (negated xdg geometry origin),
    /// set by the render driver from the committed window geometry.
    package var contentOffsetInSlot: WindowContentOffset = .init()
    package var tileEdges: TileEdges = .init()
    /// Window decoration intent (the `NSWindow.StyleMask` analog). The frame
    /// view derives the titlebar, border, and standard buttons — and thus the
    /// chrome geometry — from this. `.borderless` (the default) draws no server
    /// chrome; managed xdg toplevels are seeded `.titledResizable`. Owned by the
    /// decoration-resolution policy.
    package var styleMask: WindowStyleMask = .borderless
    /// Where a taskbar shows the window, which its minimize animation heads
    /// for: a rectangle local to the shell surface that set it with
    /// `zwlr_foreign_toplevel_handle_v1.set_rectangle`.
    package var minimizeRectangle: WindowIconRectangle?
    /// The frame the window returns to when it leaves maximized or fullscreen.
    package var restoreRect: WindowRect?
    package var restoreOutputID: DisplayID?
    /// The frame the window had before it was tiled, while it is.
    package var untiledRect: WindowRect?
    /// The frame whose size a drag gives back to a window that is maximized or
    /// tiled; nil for one that has its own size.
    package var frameOffLayout: WindowRect? {
        if tileEdges != TileEdges() { return untiledRect }
        return requestedMaximized || activeMaximized ? restoreRect : nil
    }
    /// Whether the window is to leave maximized or fullscreen, which it is in
    /// or was last configured to.
    package var leavesSpecialMode: Bool {
        guard !requestedMaximized, !requestedFullscreen else { return false }
        return activeMaximized || activeFullscreen
            || protocolState.latest.map { $0.activeMaximized || $0.activeFullscreen } ?? false
    }
    /// Stacking band (0 normal, +1 above, -1 below). `WindowList.items` is kept
    /// level-sorted by `insertionIndex`, so a level change must re-position the
    /// window into its new band — the list wires `onLevelChange` to do that.
    package var level: Int32 = 0 {
        didSet { if level != oldValue { onLevelChange?(self) } }
    }
    /// The stacking level of layer-shell's overlay layer: the one shell
    /// layer a fullscreen window does not cover.
    nonisolated package static let layerShellOverlayLevel: Int32 = 200
    /// The stacking level of a session lock's surfaces: above every other
    /// window, the overlay layer included.
    nonisolated package static let sessionLockLevel: Int32 = 1000
    /// Set by `WindowList.add` to restack this window when its `level` changes; nil
    /// before the window is added (add() does the initial band-correct placement).
    package var onLevelChange: ((Window) -> Void)?
    /// The window this one is a child of (xdg set_parent / X11 transient-for).
    /// Drives parent-child stacking: a child is kept above its parent and the
    /// family travels together on raise. `nil` for ordinary top-level windows.
    package var parentWindowID: WindowID?
    package init(id: WindowID, source: WindowSource) {
        self.id = id
        self.source = source
    }

    package func logicalSize() -> RenderSize { committedLogicalSize }

    /// Change the window's frame. The scene shows the change with `motion`
    /// at its next frame; an unchanged frame records nothing.
    package func setFrame(_ rect: WindowRect, motion: WindowFrameMotion = .immediate) {
        guard rect != frame else { return }
        frame = rect
        // An animated change stays animated until the scene takes it.
        if frameMotion != .animated || motion == .immediate { frameMotion = motion }
        changeRecorder?(.windowChanged(id))
    }

    /// Take the motion of the frame changes since the scene last took it.
    package func takeFrameMotion() -> WindowFrameMotion? {
        defer { frameMotion = nil }
        return frameMotion
    }

    /// The window's frame view (the `NSThemeFrame` analog): owns the titlebar,
    /// border, and standard window buttons derived from the style mask, with
    /// fullscreen suppression applied. Drives the chrome geometry and rendering.
    package var frameView: WindowFrameView {
        WindowFrameView(styleMask: styleMask, fullscreen: activeFullscreen)
    }

    /// The chrome reservation between the frame rect and the content rect, after
    /// fullscreen suppression. Zero for borderless / fullscreen windows.
    package var chromeInsets: WindowEdgeInsets { frameView.contentInsets }

    /// The content rect for a given frame rect, removing the chrome insets.
    /// Mirrors `NSWindow.contentRect(forFrameRect:)`.
    package func contentRect(forFrameRect frame: WindowRect) -> WindowRect {
        contentRect(forFrameRect: frame, fullscreen: activeFullscreen)
    }

    /// The content rect for a given frame rect in the fullscreen state the
    /// frame is for, which a configure moving the window into or out of
    /// fullscreen names before the window is in it. Mirrors
    /// `NSWindow.contentRect(forFrameRect:styleMask:)`.
    package func contentRect(forFrameRect frame: WindowRect, fullscreen: Bool) -> WindowRect {
        let insets = WindowFrameView(styleMask: styleMask, fullscreen: fullscreen).contentInsets
        return WindowRect(
            x: frame.x + insets.left,
            y: frame.y + insets.top,
            width: frame.width - insets.horizontal,
            height: frame.height - insets.vertical
        )
    }

    /// The frame rect for a given content rect, adding the chrome insets.
    /// Mirrors `NSWindow.frameRect(forContentRect:)`.
    package func frameRect(forContentRect content: WindowRect) -> WindowRect {
        let insets = chromeInsets
        return WindowRect(
            x: content.x - insets.left,
            y: content.y - insets.top,
            width: content.width + insets.horizontal,
            height: content.height + insets.vertical
        )
    }

    /// The client content rect for this window's frame.
    package func contentRect() -> WindowRect { contentRect(forFrameRect: frame) }

    /// The client's committed content with the server-drawn chrome around it:
    /// the outer frame its buffer fills.
    package func committedFrameSize() -> RenderSize {
        let insets = chromeInsets
        return RenderSize(
            w: committedLogicalSize.w + insets.horizontal,
            h: committedLogicalSize.h + insets.vertical)
    }

    /// Eligible to appear in the rendered scene: mapped and not hidden by
    /// minimize or an inactive space.
    package func visibleInScene() -> Bool {
        mapped && !minimized && !spaceHidden
    }
    /// Eligible to receive pointer/keyboard input: mapped, not minimized, not
    /// space-hidden, and no drag's icon.
    package func eligibleForInput() -> Bool {
        mapped && !minimized && !spaceHidden && !isDragIcon
    }
    package func isManagedAppWindow() -> Bool { managedAppWindow }

    /// Cross-level fullscreen-occlusion decision against `owner`: `false` if this
    /// window sits above the owner's level, `true` if below or a shell panel
    /// below the overlay layer, `nil` if same level (the caller breaks the tie
    /// by back-to-front z-order).
    package func occludedByFullscreen(at owner: Window) -> Bool? {
        if owner === self { return false }
        // A fullscreen window covers its output's shell panels in every layer
        // below the overlay, as macOS hides the menu bar and Dock; the
        // overlay (lock screen, notifications) stays above it.
        if source == .layerShell { return level < Self.layerShellOverlayLevel }
        if level > owner.level { return false }
        if level < owner.level { return true }
        return nil
    }

    package func consumeAckedConfigure(serial: UInt32) -> WindowPendingConfigure? {
        guard let configure = protocolState.consumeAcked(serial) else { return nil }
        applyAcceptedConfigure(configure)
        return configure
    }

    /// Adopt the states of a configure the client acknowledged. Its rect
    /// is not adopted: the frame changes when the configure's transaction
    /// applies, at the size the client chose.
    package func applyAcceptedConfigure(_ configure: WindowPendingConfigure) {
        activeMaximized = configure.activeMaximized
        activeFullscreen = configure.activeFullscreen
        specialOutputID = configure.specialOutputID
    }
}
