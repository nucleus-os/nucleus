package import BitmeadowGraphics

/// One output's applied state: the connector it is, the mode it runs, and
/// where and at what scale it sits in the desktop.
///
/// The output topology owner produces a whole new value for every change, and
/// every representation of the output (the layout's `Display`, the
/// `wl_output` and `xdg_output` objects, output-management heads) holds the
/// current value and replaces it whole. Nothing keeps a copy it can change.
package struct OutputState: Sendable, Equatable {
    package var id: DisplayID
    /// The kernel's connector name: `DP-1`, `HDMI-A-1`, `eDP-1`.
    package var name: String
    package var make: String
    package var model: String
    package var serial: String
    package var mode: DisplayMode
    /// Whether `mode` is a generated timing the display does not list.
    package var customMode: Bool
    /// The display's preferred timing.
    package var preferredMode: DisplayMode
    /// Every timing the display lists, largest and fastest first.
    package var modes: [DisplayMode]
    package var physicalWidthMM: Int32
    package var physicalHeightMM: Int32
    /// How the output shows color: what the final pass converts into.
    package var color: OutputColorState
    /// The output's origin in the desktop's logical space.
    package var logicalX: Double
    package var logicalY: Double
    /// The exact scale from logical to physical pixels.
    package var fractionalScale: Double
    /// Whether the connector can drive variable refresh.
    package var adaptiveSyncCapable: Bool
    /// Whether variable refresh is in force: never on a connector that cannot.
    package var adaptiveSync: Bool
    /// A disabled output stays connected and listed, but is driven by nothing
    /// and holds no place in the desktop.
    package var enabled: Bool

    package init(
        id: DisplayID,
        name: String,
        make: String = "",
        model: String = "",
        serial: String = "",
        mode: DisplayMode,
        customMode: Bool = false,
        preferredMode: DisplayMode? = nil,
        modes: [DisplayMode]? = nil,
        physicalWidthMM: Int32 = 0,
        physicalHeightMM: Int32 = 0,
        color: OutputColorState = .sRGBDefault,
        logicalX: Double = 0,
        logicalY: Double = 0,
        fractionalScale: Double = 1,
        adaptiveSyncCapable: Bool = false,
        adaptiveSync: Bool = false,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.make = make
        self.model = model
        self.serial = serial
        self.mode = mode
        self.customMode = customMode
        self.preferredMode = preferredMode ?? mode
        self.modes = modes ?? [mode]
        self.physicalWidthMM = physicalWidthMM
        self.physicalHeightMM = physicalHeightMM
        self.color = color
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.fractionalScale = Self.quantizedScale(fractionalScale)
        self.adaptiveSyncCapable = adaptiveSyncCapable
        self.adaptiveSync = adaptiveSync && adaptiveSyncCapable
        self.enabled = enabled
    }

    /// `scale` in the fractional-scale protocol's 1/120 steps, within 0.25
    /// to 8: the scale clients are told, and so the one the renderer
    /// composes at, or every surface would be resampled.
    package static func quantizedScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return 1 }
        return (min(8, max(0.25, scale)) * 120).rounded() / 120
    }

    /// The output's logical size in the whole points clients and tools read:
    /// rounded up, so a surface of this size covers every output pixel.
    package var wholePointSize: (width: UInt32, height: UInt32) {
        let rect = logicalRect
        return (
            UInt32(max(1, rect.width.rounded(.up))), UInt32(max(1, rect.height.rounded(.up)))
        )
    }

    /// The integer scale `wl_output.scale` and `preferred_buffer_scale`
    /// advertise: the fractional scale rounded up.
    package var scale: UInt32 { UInt32(max(1, fractionalScale.rounded(.up))) }

    package var pixelSize: PixelSize {
        PixelSize(width: mode.pixelWidth, height: mode.pixelHeight)
    }

    /// The output's extent in the desktop's logical space.
    package var logicalRect: LogicalRect {
        LogicalRect(
            x: logicalX, y: logicalY,
            width: Double(mode.pixelWidth) / fractionalScale,
            height: Double(mode.pixelHeight) / fractionalScale)
    }

    /// The human-readable description: make, model, and serial, then the
    /// connector name.
    package var description: String {
        let identity = [make, model, serial].filter { !$0.isEmpty }.joined(separator: " ")
        return identity.isEmpty ? name : "\(identity) (\(name))"
    }

    /// The interval between refreshes at the mode's rate.
    package var refreshIntervalNs: UInt64 {
        let milliHz = UInt64(max(mode.refreshMhz, 1))
        return (1_000_000_000_000 &+ milliHz / 2) / milliHz
    }
}
