/// Night light: every output's white shifted warmer at night.
///
/// The shift happens in each output's final pass, after its display's own
/// color conversion and before any gamma-control ramp, so captures and
/// screen sharing show the colors as they are, not as warmed. Night light
/// fades in and out over `NightLightConfig.fadeMinutes` at each end of its
/// schedule, evenly in perceived warmth.
public struct NightLightConfig: Codable, Equatable, Sendable {
    /// Whether night light runs. Off by default.
    public var enabled: Bool
    /// The white point at full strength, in kelvin: 3400 by default, between
    /// 1000 (candlelight) and 6500 (daylight, no shift).
    public var temperature: Double
    /// When night light is on; absent means all the time while `enabled`.
    public var schedule: NightLightSchedule?

    /// The minutes night light takes to fade in after `schedule.from` and out
    /// after `schedule.to`.
    public static let fadeMinutes = 30

    /// Creates a night light setting.
    public init(enabled: Bool, temperature: Double, schedule: NightLightSchedule? = nil) {
        self.enabled = enabled
        self.temperature = temperature
        self.schedule = schedule
    }

    /// Night light off, at 3400 K when turned on, with no schedule.
    public static let defaults = NightLightConfig(enabled: false, temperature: 3400)

    /// Returns this setting with every field `part` sets replaced.
    public func applying(_ part: NightLightConfigPart) -> NightLightConfig {
        NightLightConfig(
            enabled: part.enabled ?? enabled,
            temperature: part.temperature ?? temperature,
            schedule: part.schedule ?? schedule)
    }
}

/// The daily times night light starts and ends, in the session's local time,
/// as 24-hour `HH:MM`. A `from` later than `to` spans midnight, which is the
/// usual case (`"21:00"` to `"07:00"`).
public struct NightLightSchedule: Codable, Equatable, Sendable {
    /// When night light starts fading in.
    public var from: String
    /// When night light starts fading out.
    public var to: String

    /// Creates a schedule from `from` to `to`, each `HH:MM`.
    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }

    /// The minutes after midnight `time` names, or nil when it is not a
    /// 24-hour `HH:MM`.
    public static func minuteOfDay(_ time: String) -> Int? {
        let parts = time.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
            let hour = Int(parts[0]), let minute = Int(parts[1]),
            (0..<24).contains(hour), (0..<60).contains(minute)
        else { return nil }
        return hour * 60 + minute
    }
}

/// Night light as a file states it. An absent field keeps the base value.
public struct NightLightConfigPart: Decodable, Equatable, Sendable {
    /// Overrides `NightLightConfig.enabled` when present.
    public var enabled: Bool?
    /// Overrides `NightLightConfig.temperature` when present.
    public var temperature: Double?
    /// Overrides `NightLightConfig.schedule` when present.
    public var schedule: NightLightSchedule?

    /// Creates a part that sets the given fields.
    public init(
        enabled: Bool? = nil, temperature: Double? = nil, schedule: NightLightSchedule? = nil
    ) {
        self.enabled = enabled
        self.temperature = temperature
        self.schedule = schedule
    }
}
