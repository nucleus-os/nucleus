/// Range checks that decoding cannot express.
///
/// `Codable` proves a value is a number; it cannot prove the number is one
/// libinput will accept. A setting that is silently clamped is a setting the
/// user believes they changed, so out-of-range values are reported rather than
/// quietly corrected — the clamp still happens, but it is not a secret.
extension BitmeadowConfiguration {
    /// Returns every setting whose value decoded but lies outside the range the
    /// runtime accepts, or an empty array when every value is in range.
    public func validate() -> [ConfigValidationIssue] {
        var issues: [ConfigValidationIssue] = []
        input.validate(into: &issues)
        shell.validate(into: &issues)
        nightLight.validate(into: &issues)
        for (index, output) in outputs.enumerated() {
            output.validate(at: ["outputs", "[\(index)]"], into: &issues)
        }
        return issues
    }
}

extension OutputConfig {
    func validate(at path: [String], into issues: inout [ConfigValidationIssue]) {
        if let mode {
            for (key, value) in [("width", mode.width), ("height", mode.height)]
            where !(64...16_384).contains(value) {
                issues.append(
                    ConfigValidationIssue(
                        severity: .error, message: "must be between 64 and 16384 pixels",
                        keyPath: path + ["mode", key]))
            }
            if let refresh = mode.refresh, !(refresh > 0 && refresh <= 1_000) {
                issues.append(
                    ConfigValidationIssue(
                        severity: .error, message: "must be above 0 and at most 1000 Hz",
                        keyPath: path + ["mode", "refresh"]))
            }
        }
        if let scale, !(scale.isFinite && (0.25...8).contains(scale)) {
            issues.append(
                ConfigValidationIssue(
                    severity: .error, message: "must be between 0.25 and 8",
                    keyPath: path + ["scale"]))
        }
        // The compositor resolves no working directory or home: a profile is
        // where an absolute path says it is.
        if let colorProfile, !colorProfile.hasPrefix("/") {
            issues.append(
                ConfigValidationIssue(
                    severity: .error,
                    message: "must be an absolute path to an ICC profile",
                    keyPath: path + ["color_profile"]))
        }
        if let sdrWhite, !(80...1_000).contains(sdrWhite) {
            issues.append(
                ConfigValidationIssue(
                    severity: .error, message: "must be between 80 and 1000 cd/m²",
                    keyPath: path + ["sdr_white"]))
        }
    }
}

extension NightLightConfig {
    func validate(into issues: inout [ConfigValidationIssue]) {
        if !(1_000...6_500).contains(temperature) {
            issues.append(
                ConfigValidationIssue(
                    severity: .error, message: "must be between 1000 and 6500 kelvin",
                    keyPath: ["night_light", "temperature"]))
        }
        guard let schedule else { return }
        for (key, time) in [("from", schedule.from), ("to", schedule.to)]
        where NightLightSchedule.minuteOfDay(time) == nil {
            issues.append(
                ConfigValidationIssue(
                    severity: .error, message: "must be a 24-hour time, HH:MM",
                    keyPath: ["night_light", "schedule", key]))
        }
    }
}

extension ShellPreferences {
    func validate(into issues: inout [ConfigValidationIssue]) {
        if cursorTheme.isEmpty || cursorTheme.utf8.count > 4 * 1024 {
            issues.append(
                ConfigValidationIssue(
                    severity: .error,
                    message:
                        "must be a non-empty UTF-8 name no longer than 4096 bytes",
                    keyPath: ["shell", "cursor_theme"]))
        }
        if idleTimeoutSeconds == 0
            || idleTimeoutSeconds > UInt32.max / 1000
        {
            issues.append(
                ConfigValidationIssue(
                    severity: .error,
                    message:
                        "must be between 1 and \(UInt32.max / 1000) seconds",
                    keyPath: ["shell", "idle_timeout_seconds"]))
        }
    }
}

/// One setting whose value decoded but lies outside the range the runtime
/// accepts.
public struct ConfigValidationIssue: Equatable, Sendable {
    /// How the runtime treats an out-of-range value.
    public enum Severity: Equatable, Sendable {
        /// The value cannot take effect.
        case error
        /// The runtime clamps the value into range.
        case warning
    }

    /// Whether the value cannot take effect or is clamped.
    public var severity: Severity
    /// The accepted range in words, such as `must be between -1 and 1;
    /// clamped`.
    public var message: String
    /// The file keys leading to the setting, such as `["input", "mouse",
    /// "accel_speed"]`.
    public var keyPath: [String]

    /// Creates an issue for the setting at `keyPath`.
    public init(
        severity: Severity,
        message: String,
        keyPath: [String]
    ) {
        self.severity = severity
        self.message = message
        self.keyPath = keyPath
    }
}

extension InputConfig {
    func validate(into issues: inout [ConfigValidationIssue]) {
        accelSpeedRange(
            touchpad.accelSpeed, at: ["input", "touchpad"], into: &issues)
        accelSpeedRange(
            mouse.accelSpeed, at: ["input", "mouse"], into: &issues)
        accelSpeedRange(
            trackpoint.accelSpeed, at: ["input", "trackpoint"], into: &issues)
        accelSpeedRange(
            trackball.accelSpeed, at: ["input", "trackball"], into: &issues)

        if keyboard.repeatRate > 1000 {
            issues.append(
                ConfigValidationIssue(
                    severity: .warning,
                    message: "must be 1000 or less; clamped",
                    keyPath: ["input", "keyboard", "repeat_rate"]))
        }
    }

    private func accelSpeedRange(
        _ value: Double,
        at path: [String],
        into issues: inout [ConfigValidationIssue]
    ) {
        guard value < -1 || value > 1 else { return }
        issues.append(
            ConfigValidationIssue(
                severity: .warning,
                message: "must be between -1 and 1; clamped",
                keyPath: path + ["accel_speed"]))
    }
}
