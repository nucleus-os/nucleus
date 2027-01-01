public enum BitmeadowDesktopCapabilityKind: String, Sendable, CaseIterable {
    case compositor = "wl_compositor"
    case subcompositor = "wl_subcompositor"
    case sharedMemory = "wl_shm"
    case output = "wl_output"
    case seat = "wl_seat"
    case layerShell = "zwlr_layer_shell_v1"
    case foreignToplevel = "zwlr_foreign_toplevel_manager_v1"
    case sessionLock = "ext_session_lock_manager_v1"
    case screencopy = "zwlr_screencopy_manager_v1"
    case viewporter = "wp_viewporter"
    case fractionalScale = "wp_fractional_scale_manager_v1"
    case outputDescription = "zxdg_output_manager_v1"
    case textInput = "zwp_text_input_manager_v3"
    case cursorShape = "wp_cursor_shape_manager_v1"
    /// Trackpad pinches and holds: magnify and rotate, and fingers resting
    /// on the pad.
    case pointerGestures = "zwp_pointer_gestures_v1"
    /// Pen tablets: a stylus or eraser's position, pressure, and buttons.
    case tablet = "zwp_tablet_manager_v2"
    case dataControl = "ext_data_control_manager_v1"
    case dataDevice = "wl_data_device_manager"
    case windowManagement = "xdg_wm_base"
    case dmaBuf = "zwp_linux_dmabuf_v1"
    case drmSyncobj = "wp_linux_drm_syncobj_manager_v1"
    case presentationTiming = "wp_presentation"
    /// Per-surface commit times, which hold a window's update until the
    /// presentation its frame aims at.
    case commitTiming = "wp_commit_timing_manager_v1"
    case idleNotification = "ext_idle_notifier_v1"
    case alphaModifier = "wp_alpha_modifier_v1"
    /// Color management: the color space each surface's buffers are in, and
    /// the space the compositor prefers for it.
    case colorManagement = "wp_color_manager_v1"
}

public struct BitmeadowDesktopSubsurfaceConfiguration:
    Sendable, Equatable
{
    public var x: Int32
    public var y: Int32

    public init(x: Int32 = 0, y: Int32 = 0) {
        self.x = x
        self.y = y
    }
}

public struct BitmeadowDesktopWindowConfiguration: Sendable, Equatable {
    public var title: String
    public var applicationID: String

    public init(title: String, applicationID: String) {
        self.title = title
        self.applicationID = applicationID
    }
}

public struct BitmeadowDesktopPopupConfiguration: Sendable, Equatable {
    public var width: Int32
    public var height: Int32
    public var anchorX: Int32
    public var anchorY: Int32
    public var anchorWidth: Int32
    public var anchorHeight: Int32

    public init(
        width: Int32,
        height: Int32,
        anchorX: Int32,
        anchorY: Int32,
        anchorWidth: Int32,
        anchorHeight: Int32
    ) {
        precondition(width > 0 && height > 0)
        precondition(anchorWidth > 0 && anchorHeight > 0)
        self.width = width
        self.height = height
        self.anchorX = anchorX
        self.anchorY = anchorY
        self.anchorWidth = anchorWidth
        self.anchorHeight = anchorHeight
    }
}

public enum BitmeadowDesktopWindowEvent: Sendable, Equatable {
    case configured(width: Int32, height: Int32, serial: UInt32)
    case closeRequested
    /// The compositor's preferred scale for the window's surface, such as
    /// `1.25` or `2`. Render the next buffer at the logical size times this
    /// scale and display it at the logical size with
    /// `BitmeadowDesktopWindow.setDestinationSize(width:height:)`.
    case preferredScale(Double)
}

public enum BitmeadowDesktopPopupEvent: Sendable, Equatable {
    case configured(
        x: Int32, y: Int32, width: Int32, height: Int32, serial: UInt32)
    case dismissed
}

public enum BitmeadowDesktopWindowError: Error, Sendable, Equatable {
    case capabilityUnavailable
    case protocolFailure
}

@MainActor
public final class BitmeadowDesktopCapability {
    public let kind: BitmeadowDesktopCapabilityKind
    public let generation: UInt64
    public private(set) var isValid: Bool

    public init(
        kind: BitmeadowDesktopCapabilityKind,
        generation: UInt64
    ) {
        self.kind = kind
        self.generation = generation
        self.isValid = true
    }

    public func invalidate() {
        isValid = false
    }
}

public enum BitmeadowDesktopLifecycleEvent {
    case capabilityAvailable(BitmeadowDesktopCapability)
    case capabilityUnavailable(
        kind: BitmeadowDesktopCapabilityKind,
        generation: UInt64)
    case compositorDisconnected
}
