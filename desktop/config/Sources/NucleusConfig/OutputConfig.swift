/// Where an output sits in the desktop's logical coordinate space.
public struct OutputPosition: Codable, Equatable, Sendable {
    /// Horizontal position of the output's top-left corner, in logical
    /// coordinates.
    public var x: Double
    /// Vertical position of the output's top-left corner, in logical
    /// coordinates.
    public var y: Double

    /// Creates a position at (`x`, `y`).
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// The timing an output runs at: its size in pixels and its refresh rate.
public struct OutputMode: Codable, Equatable, Sendable {
    /// Width in pixels.
    public var width: UInt32
    /// Height in pixels.
    public var height: UInt32
    /// Refresh rate in hertz. Absent means the highest rate the display lists
    /// at this size. The listed rate nearest this one, within 1 Hz, is used.
    public var refresh: Double?
    /// Whether to drive a timing the display does not list, generated with
    /// VESA CVT, when none within 1 Hz of `refresh` is listed. A display can
    /// refuse a timing outside its specification and show nothing, so a
    /// timing is only generated when this says to; without `refresh` it runs
    /// at 60 Hz. Absent means false.
    public var custom: Bool?

    /// Creates a mode of `width`×`height` pixels at `refresh` hertz.
    public init(width: UInt32, height: UInt32, refresh: Double? = nil, custom: Bool? = nil) {
        self.width = width
        self.height = height
        self.refresh = refresh
        self.custom = custom
    }
}

/// Per-output configuration.
///
/// Deliberately narrow: it carries only settings the compositor can actually
/// apply today. Transform remains absent because a settings key that silently
/// does nothing is worse than a missing one: a user who writes it concludes the
/// compositor is broken rather than that the feature is unimplemented.
public struct OutputConfig: Codable, Equatable, Sendable {
    /// The output this entry configures: its connector name, as
    /// `nucleus msg outputs` reports it (`DP-1`, `HDMI-A-1`), or the make,
    /// model, and serial of the display plugged into it, separated by spaces,
    /// which follow that display to any connector. An entry naming the
    /// display takes precedence over one naming its connector.
    public var name: String
    /// Whether the output is driven. Absent means enabled. A disabled output
    /// stays connected and listed, but shows nothing and holds no place in
    /// the desktop. The last enabled output stays enabled.
    public var enabled: Bool?
    /// The timing the output runs at. Absent means the display's preferred
    /// size at its highest listed refresh. A mode the display does not list,
    /// without `custom`, leaves the output at its preferred mode, and
    /// `nucleus msg outputs` reports why.
    public var mode: OutputMode?
    /// Fractional scale, from 0.25 to 8, applied in steps of 1/120, the unit
    /// clients receive it in. Absent means the session default.
    public var scale: Double?
    /// Logical position. Absent means automatic placement, which is a real
    /// choice rather than a missing value, so it stays optional after
    /// resolution too.
    public var position: OutputPosition?
    /// Variable refresh rate. Absent means the compositor's own default, which
    /// drives VRR for fullscreen direct scanout on any capable connector — so
    /// the value that matters most here is an explicit `false`, for a panel
    /// that flickers or shifts brightness under it.
    public var adaptiveSync: Bool?
    /// The path of an ICC display profile that characterizes the output's
    /// colors, overriding what its EDID reports. Absent means the EDID's
    /// characterization, or sRGB when it has none. A profile that cannot be
    /// read or is not an RGB display profile is reported as a configuration
    /// error naming the file, and the output keeps its EDID characterization.
    public var colorProfile: String?
    /// Whether the output runs in HDR10: BT.2020 primaries and the PQ
    /// transfer function, signaled to the display with its luminance range.
    /// Applies only where the display's EDID and the connector support HDR10;
    /// elsewhere the output stays SDR and reports why. An HDR output's colors
    /// follow its EDID; `color_profile` characterizes its SDR mode. Absent
    /// means false.
    public var hdr: Bool?
    /// The luminance, in cd/m², SDR white shows at on an HDR output: its
    /// brightness. SDR content dims or brightens with it, and HDR content
    /// keeps its highlights above it, up to what the display reaches. Between
    /// 80 and 1000; absent means 203, after ITU-R BT.2408.
    public var sdrWhite: Double?

    /// Creates the override for connector `name`. A `nil` setting keeps its
    /// default.
    public init(
        name: String,
        enabled: Bool? = nil,
        mode: OutputMode? = nil,
        scale: Double? = nil,
        position: OutputPosition? = nil,
        adaptiveSync: Bool? = nil,
        colorProfile: String? = nil,
        hdr: Bool? = nil,
        sdrWhite: Double? = nil
    ) {
        self.name = name
        self.enabled = enabled
        self.mode = mode
        self.scale = scale
        self.position = position
        self.adaptiveSync = adaptiveSync
        self.colorProfile = colorProfile
        self.hdr = hdr
        self.sdrWhite = sdrWhite
    }

    /// SDR white on an HDR output when the configuration names none, in
    /// cd/m².
    public static let defaultSDRWhite = 203.0
}

extension Array where Element == OutputConfig {
    /// The entry for a connector, if the file names it.
    public func entry(named name: String) -> OutputConfig? {
        first { $0.name == name }
    }

    /// The entry for the output on `connector` showing the display `make`,
    /// `model`, and `serial`: one naming the display, else one naming the
    /// connector.
    public func entry(
        connector: String, make: String, model: String, serial: String
    ) -> OutputConfig? {
        let display = [make, model, serial].filter { !$0.isEmpty }.joined(separator: " ")
        return (display.isEmpty ? nil : entry(named: display)) ?? entry(named: connector)
    }
}
