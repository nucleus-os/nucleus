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

/// Per-output configuration.
///
/// Deliberately narrow: it carries only settings the compositor can actually
/// apply today. Mode and transform remain absent — both need renderer work that
/// does not exist — because a settings key that silently does nothing is worse
/// than a missing one: a user who writes it concludes the compositor is broken
/// rather than that the feature is unimplemented.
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
    /// Fractional scale. Absent means the session default.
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

    /// Creates the override for connector `name`. A `nil` setting keeps its
    /// default.
    public init(
        name: String,
        enabled: Bool? = nil,
        scale: Double? = nil,
        position: OutputPosition? = nil,
        adaptiveSync: Bool? = nil,
        colorProfile: String? = nil
    ) {
        self.name = name
        self.enabled = enabled
        self.scale = scale
        self.position = position
        self.adaptiveSync = adaptiveSync
        self.colorProfile = colorProfile
    }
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
