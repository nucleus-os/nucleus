/// Desktop preferences the shell process applies.
public struct ShellPreferences: Codable, Equatable, Sendable {
    /// Name of the cursor theme; `default` unless the file sets one. Must be
    /// non-empty and at most 4096 bytes of UTF-8.
    public var cursorTheme: String
    /// Seconds without input before the session goes idle and locks; 300 by
    /// default. Must be between 1 and `UInt32.max / 1000`.
    public var idleTimeoutSeconds: UInt32

    /// Creates preferences with every field set.
    public init(
        cursorTheme: String,
        idleTimeoutSeconds: UInt32
    ) {
        self.cursorTheme = cursorTheme
        self.idleTimeoutSeconds = idleTimeoutSeconds
    }

    /// The built-in preferences: the `default` cursor theme and a five-minute
    /// idle timeout.
    public static let defaults = ShellPreferences(
        cursorTheme: "default",
        idleTimeoutSeconds: 300)

    /// Returns these preferences with every field `part` sets replaced.
    public func applying(
        _ part: ShellPreferencesPart
    ) -> ShellPreferences {
        ShellPreferences(
            cursorTheme: part.cursorTheme ?? cursorTheme,
            idleTimeoutSeconds:
                part.idleTimeoutSeconds ?? idleTimeoutSeconds)
    }
}

/// Shell preferences as a file states them. An absent field keeps the base
/// value.
public struct ShellPreferencesPart:
    Decodable, Equatable, Sendable
{
    /// Overrides `ShellPreferences.cursorTheme` when present.
    public var cursorTheme: String?
    /// Overrides `ShellPreferences.idleTimeoutSeconds` when present.
    public var idleTimeoutSeconds: UInt32?

    /// Creates a part that sets the given fields.
    public init(
        cursorTheme: String? = nil,
        idleTimeoutSeconds: UInt32? = nil
    ) {
        self.cursorTheme = cursorTheme
        self.idleTimeoutSeconds = idleTimeoutSeconds
    }
}
