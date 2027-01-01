/// The complete Bitmeadow configuration.
///
/// Two parallel shapes, and the split is load-bearing rather than stylistic:
///
/// - `BitmeadowConfiguration` is what the runtime reads. Every field is present.
/// - `BitmeadowConfigurationPart` is what a file decodes into. Every field is
///   optional, so a file that sets one setting is valid and says nothing about
///   the rest.
///
/// Synthesized `Decodable` does not apply a property's default for a missing
/// key — it throws `keyNotFound` — so a single struct carrying defaults could
/// not decode a partial file at all. Resolution is therefore a merge, which is
/// also what gives layering (built-in defaults ← file ← runtime override) for
/// free instead of as a retrofit.
public struct BitmeadowConfiguration: Codable, Equatable, Sendable {
    /// Schema version of the file this was resolved from. Written by the
    /// exporter so a future reader knows which migrations to run.
    public var configVersion: Int
    /// Input device settings for every device class.
    public var input: InputConfig
    /// The complete binding table. A file's `binds` replaces this outright
    /// rather than merging, so the file is the whole truth about what is bound.
    public var binds: [KeyBind]
    /// Preferences the shell process applies.
    public var shell: ShellPreferences
    /// Per-output overrides, keyed by connector name. Empty by default: an
    /// unnamed output takes the session defaults and automatic placement.
    public var outputs: [OutputConfig]
    /// Night light, for every output.
    public var nightLight: NightLightConfig

    /// Creates a complete configuration. Omitted shell preferences and night
    /// light take their defaults.
    public init(
        configVersion: Int,
        input: InputConfig,
        binds: [KeyBind],
        outputs: [OutputConfig],
        shell: ShellPreferences = .defaults,
        nightLight: NightLightConfig = .defaults
    ) {
        self.configVersion = configVersion
        self.input = input
        self.binds = binds
        self.outputs = outputs
        self.shell = shell
        self.nightLight = nightLight
    }

    /// The configuration schema version this build reads and writes.
    public static let currentVersion = 1

    /// The built-in configuration: default input and shell settings, the
    /// default binding table, and no per-output overrides.
    public static let defaults = BitmeadowConfiguration(
        configVersion: currentVersion,
        input: .defaults,
        binds: DefaultBinds.table,
        outputs: [],
        shell: .defaults)

    /// The value the unknown-key audit compares against.
    ///
    /// Identical to `defaults` except that every array carries at least one
    /// element. The auditor derives valid keys from a reference value, so an
    /// array that is empty by default would leave its elements unaudited — a
    /// typo inside `outputs` would pass silently. Populating a reference here
    /// rather than in `defaults` keeps the shipped defaults honest while still
    /// deriving the key set from the real types, so it cannot drift.
    /// Canonical shape used by configuration decoders to audit unknown keys.
    /// Array fields contain one representative element so their element schema
    /// remains discoverable without granting the model filesystem authority.
    public static let schemaReference = BitmeadowConfiguration(
        configVersion: currentVersion,
        input: .defaults,
        binds: DefaultBinds.table,
        outputs: [
            OutputConfig(
                name: "",
                enabled: true,
                mode: OutputMode(width: 0, height: 0, refresh: 0, custom: false),
                scale: 1,
                position: OutputPosition(x: 0, y: 0),
                adaptiveSync: true,
                colorProfile: "",
                hdr: false,
                sdrWhite: 0)
        ],
        shell: .defaults,
        nightLight: NightLightConfig(
            enabled: false, temperature: 3400,
            schedule: NightLightSchedule(from: "", to: "")))

    /// Returns this configuration with every field `part` sets replaced.
    /// `binds` and `outputs` replace whole arrays; nested sections merge field
    /// by field.
    public func applying(_ part: BitmeadowConfigurationPart) -> BitmeadowConfiguration {
        BitmeadowConfiguration(
            configVersion: part.configVersion ?? configVersion,
            input: input.applying(part.input ?? InputConfigPart()),
            binds: part.binds ?? binds,
            outputs: part.outputs ?? outputs,
            shell: shell.applying(
                part.shell ?? ShellPreferencesPart()),
            nightLight: nightLight.applying(part.nightLight ?? NightLightConfigPart()))
    }
}

/// A configuration as a file states it. Every field is optional, and an absent
/// field leaves the base value in place when the part is applied.
public struct BitmeadowConfigurationPart: Decodable, Equatable, Sendable {
    /// The schema version the file declares.
    public var configVersion: Int?
    /// Input settings the file sets.
    public var input: InputConfigPart?
    /// A binding table that replaces the base table outright.
    public var binds: [KeyBind]?
    /// Per-output overrides that replace the base list outright.
    public var outputs: [OutputConfig]?
    /// Shell preferences the file sets.
    public var shell: ShellPreferencesPart?
    /// Night light settings the file sets.
    public var nightLight: NightLightConfigPart?

    /// Creates a part that sets nothing.
    public init() {}
}
