public import BitmeadowConfig

public enum ShellPolicyRequestKind:
    String, Codable, Sendable, Equatable
{
    case setCursorTheme
    case selectWindowMenuItem
}

public struct ShellPolicyRequest: Codable, Sendable, Equatable {
    public var protocolVersion: UInt16
    public var kind: ShellPolicyRequestKind
    public var cursorTheme: String?
    public var windowID: UInt64?
    public var windowMenuVerb: UInt32?

    public init(
        protocolVersion: UInt16 = SessionProtocolVersion.current,
        kind: ShellPolicyRequestKind,
        cursorTheme: String? = nil,
        windowID: UInt64? = nil,
        windowMenuVerb: UInt32? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.kind = kind
        self.cursorTheme = cursorTheme
        self.windowID = windowID
        self.windowMenuVerb = windowMenuVerb
    }
}

public enum ShellPolicyPublicationKind:
    String, Codable, Sendable, Equatable
{
    case ready
    case acceptedAction
    case windowMenuOffered
}

public struct ShellPolicyPublication: Codable, Sendable, Equatable {
    public var protocolVersion: UInt16
    public var kind: ShellPolicyPublicationKind
    public var action: BindAction?
    public var configurationIndex: UInt32?
    public var configurationEpoch: ConfigurationServiceEpoch?
    public var configurationGeneration: ConfigurationGeneration?
    public var windowID: UInt64?
    public var x: Double?
    public var y: Double?
    public var windowCapabilities: UInt32?
    /// Whether the session is locked, in a `ready` publication. The shell
    /// that receives it replaces one that died, and takes the lock over
    /// unless another client holds it.
    public var sessionLocked: Bool?

    public init(
        protocolVersion: UInt16 = SessionProtocolVersion.current,
        kind: ShellPolicyPublicationKind,
        action: BindAction? = nil,
        configurationIndex: UInt32? = nil,
        configurationEpoch: ConfigurationServiceEpoch? = nil,
        configurationGeneration: ConfigurationGeneration? = nil,
        windowID: UInt64? = nil,
        x: Double? = nil,
        y: Double? = nil,
        windowCapabilities: UInt32? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.kind = kind
        self.action = action
        self.configurationIndex = configurationIndex
        self.configurationEpoch = configurationEpoch
        self.configurationGeneration = configurationGeneration
        self.windowID = windowID
        self.x = x
        self.y = y
        self.windowCapabilities = windowCapabilities
    }
}
