/// The configuration consumed by the render-server process.
///
/// This is the complete policy surface that may affect privileged input,
/// window-management, output, and composition behavior. The server remains the
/// only raw global-key matcher.
public struct RenderServerConfiguration: Codable, Equatable, Sendable {
    /// Input device settings for every device class.
    public var input: InputConfig
    /// The complete binding table the server matches raw key events against.
    public var binds: [KeyBind]
    /// Per-output overrides, keyed by connector name.
    public var outputs: [OutputConfig]
    /// Night light, which the compositor applies in each output's final pass.
    public var nightLight: NightLightConfig

    /// Creates a render-server projection from its parts.
    public init(
        input: InputConfig,
        binds: [KeyBind],
        outputs: [OutputConfig],
        nightLight: NightLightConfig = .defaults
    ) {
        self.input = input
        self.binds = binds
        self.outputs = outputs
        self.nightLight = nightLight
    }
}

/// The read-only configuration consumed by the shell process.
///
/// Binding entries are descriptive copies. The shell may display them and
/// execute actions accepted by the server, but it never matches raw keys.
public struct ShellConfiguration: Codable, Equatable, Sendable {
    /// The binding table, for display only; the server alone matches keys.
    public var displayedBinds: [KeyBind]
    /// Name of the cursor theme the shell publishes to the desktop.
    public var cursorTheme: String
    /// Seconds without input before the shell treats the session as idle and
    /// locks it.
    public var idleTimeoutSeconds: UInt32

    /// Creates a shell projection. Omitted preferences take their values from
    /// `ShellPreferences.defaults`.
    public init(
        displayedBinds: [KeyBind],
        cursorTheme: String = ShellPreferences.defaults.cursorTheme,
        idleTimeoutSeconds: UInt32 =
            ShellPreferences.defaults.idleTimeoutSeconds
    ) {
        self.displayedBinds = displayedBinds
        self.cursorTheme = cursorTheme
        self.idleTimeoutSeconds = idleTimeoutSeconds
    }
}

extension BitmeadowConfiguration {
    /// The part of this configuration the render server receives.
    public var renderServerProjection: RenderServerConfiguration {
        RenderServerConfiguration(
            input: input,
            binds: binds,
            outputs: outputs,
            nightLight: nightLight)
    }

    /// The part of this configuration the shell receives.
    public var shellProjection: ShellConfiguration {
        ShellConfiguration(
            displayedBinds: binds,
            cursorTheme: shell.cursorTheme,
            idleTimeoutSeconds: shell.idleTimeoutSeconds)
    }
}
