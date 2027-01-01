import Foundation
package import BitmeadowConfig
package import BitmeadowPresentation

package enum ControlProtocolVersion {
    package static let current: UInt16 = 2
}

package struct ControlRequestID:
    RawRepresentable, Codable, Hashable, Sendable
{
    package var rawValue: UInt64

    package init(rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

package struct ControlRequestEnvelope: Codable, Equatable, Sendable {
    package var protocolVersion: UInt16
    package var requestId: ControlRequestID
    package var requestID: ControlRequestID { requestId }
    package var request: ControlRequest

    package init(
        protocolVersion: UInt16 = ControlProtocolVersion.current,
        requestID: ControlRequestID,
        request: ControlRequest
    ) {
        self.protocolVersion = protocolVersion
        requestId = requestID
        self.request = request
    }
}

package struct ControlResponseEnvelope: Codable, Equatable, Sendable {
    package var protocolVersion: UInt16
    package var requestId: ControlRequestID
    package var requestID: ControlRequestID { requestId }
    package var response: ControlResponse

    package init(
        protocolVersion: UInt16 = ControlProtocolVersion.current,
        requestID: ControlRequestID,
        response: ControlResponse
    ) {
        self.protocolVersion = protocolVersion
        requestId = requestID
        self.response = response
    }
}

package enum ControlProtocolError: Error, Equatable, Sendable {
    case unsupportedVersion(expected: UInt16, actual: UInt16)
    case mismatchedRequestID(
        expected: ControlRequestID,
        actual: ControlRequestID)
}

/// One deterministic JSON envelope is carried in each `SOCK_SEQPACKET` packet.
package enum ControlRequest: Codable, Equatable, Sendable {
    case version
    case action(BindAction)
    /// Bring a window to the front and give it the keyboard, restoring it
    /// first when it is minimized.
    case activateWindow(UInt64)
    case configuration
    case reloadConfiguration
    case validateConfiguration(String)
    case replaceConfiguration(String)
    case exportConfiguration
    case outputs
    case binds
    /// Every mapped window in the compositor's model.
    case windows
    /// Each output's presentation record.
    case frames
    /// Stream events on this connection until either end closes it.
    case watch(ControlWatch)
    /// One output's next frame, from the source named.
    case capture(ControlCaptureRequest)
    /// Every frame an output shows, into a shared ring, until the client
    /// closes the connection.
    case record(ControlRecordRequest)
    /// Start an application in a unit of its own.
    case launch(ControlLaunch)

    private enum CodingKeys: String, CodingKey {
        case request
        case action
        case source
        case watch
        case capture
        case record
        case window
        case launch
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .request)
        switch name {
        case "version": self = .version
        case "configuration": self = .configuration
        case "reload-configuration": self = .reloadConfiguration
        case "validate-configuration":
            self = .validateConfiguration(
                try container.decode(String.self, forKey: .source))
        case "replace-configuration":
            self = .replaceConfiguration(
                try container.decode(String.self, forKey: .source))
        case "export-configuration": self = .exportConfiguration
        case "outputs": self = .outputs
        case "binds": self = .binds
        case "windows": self = .windows
        case "frames": self = .frames
        case "watch": self = .watch(try container.decode(ControlWatch.self, forKey: .watch))
        case "capture":
            self = .capture(try container.decode(ControlCaptureRequest.self, forKey: .capture))
        case "record":
            self = .record(try container.decode(ControlRecordRequest.self, forKey: .record))
        case "action":
            self = .action(
                try container.decode(BindAction.self, forKey: .action))
        case "activate-window":
            self = .activateWindow(try container.decode(UInt64.self, forKey: .window))
        case "launch":
            self = .launch(try container.decode(ControlLaunch.self, forKey: .launch))
        default:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath + [CodingKeys.request],
                    debugDescription: "unknown request '\(name)'"))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .version:
            try container.encode("version", forKey: .request)
        case .configuration:
            try container.encode("configuration", forKey: .request)
        case .reloadConfiguration:
            try container.encode("reload-configuration", forKey: .request)
        case .validateConfiguration(let source):
            try container.encode("validate-configuration", forKey: .request)
            try container.encode(source, forKey: .source)
        case .replaceConfiguration(let source):
            try container.encode("replace-configuration", forKey: .request)
            try container.encode(source, forKey: .source)
        case .exportConfiguration:
            try container.encode("export-configuration", forKey: .request)
        case .outputs:
            try container.encode("outputs", forKey: .request)
        case .binds:
            try container.encode("binds", forKey: .request)
        case .windows:
            try container.encode("windows", forKey: .request)
        case .frames:
            try container.encode("frames", forKey: .request)
        case .watch(let watch):
            try container.encode("watch", forKey: .request)
            try container.encode(watch, forKey: .watch)
        case .capture(let capture):
            try container.encode("capture", forKey: .request)
            try container.encode(capture, forKey: .capture)
        case .record(let record):
            try container.encode("record", forKey: .request)
            try container.encode(record, forKey: .record)
        case .action(let action):
            try container.encode("action", forKey: .request)
            try container.encode(action, forKey: .action)
        case .activateWindow(let window):
            try container.encode("activate-window", forKey: .request)
            try container.encode(window, forKey: .window)
        case .launch(let launch):
            try container.encode("launch", forKey: .request)
            try container.encode(launch, forKey: .launch)
        }
    }
}

/// A timing an output can run at.
package struct ControlOutputMode: Codable, Equatable, Sendable {
    package var width: UInt32
    package var height: UInt32
    package var refreshMillihertz: Int32

    package init(width: UInt32, height: UInt32, refreshMillihertz: Int32) {
        self.width = width
        self.height = height
        self.refreshMillihertz = refreshMillihertz
    }
}

package struct ControlOutput: Codable, Equatable, Sendable {
    package var path: ControlDisplayPath?
    package var requestedHdr = false
    package var requestedVrr: Bool?
    package var id: OutputID
    package var name: String
    /// The output's size in the desktop's logical coordinates.
    package var width: UInt32
    package var height: UInt32
    /// The refresh the output presents at now.
    package var refreshMillihertz: UInt32
    package var scale: Double
    package var x: Int32
    package var y: Int32
    package var enabled: Bool
    /// How the output shows color, in one line.
    package var color: String
    /// Why the configuration's ICC profile does not characterize the output.
    package var colorProfileError: String?
    /// Why the output runs in SDR although the configuration asks for HDR10.
    package var hdrError: String?
    /// The timing the output runs at, in pixels.
    package var mode: ControlOutputMode
    /// Whether `mode` is a generated timing the display does not list.
    package var customMode: Bool
    /// Every timing the display lists, largest and fastest first.
    package var modes: [ControlOutputMode]
    /// Why the output does not run the mode the configuration names.
    package var modeError: String?
    /// Whether the connector and its display can vary their refresh rate.
    package var adaptiveSyncCapable: Bool

    package init(
        id: OutputID,
        name: String,
        width: UInt32,
        height: UInt32,
        refreshMillihertz: UInt32,
        scale: Double,
        x: Int32,
        y: Int32,
        enabled: Bool,
        color: String = "",
        colorProfileError: String? = nil,
        hdrError: String? = nil,
        mode: ControlOutputMode,
        customMode: Bool = false,
        modes: [ControlOutputMode] = [],
        modeError: String? = nil,
        adaptiveSyncCapable: Bool = false
    ) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.refreshMillihertz = refreshMillihertz
        self.scale = scale
        self.x = x
        self.y = y
        self.enabled = enabled
        self.color = color
        self.colorProfileError = colorProfileError
        self.hdrError = hdrError
        self.mode = mode
        self.customMode = customMode
        self.modes = modes
        self.modeError = modeError
        self.adaptiveSyncCapable = adaptiveSyncCapable
    }
}

package enum ControlErrorCode: String, Codable, Equatable, Sendable {
    case invalidRequest
    case ownerUnavailable
    case staleGeneration
    case unauthorized
    case rejected
    case internalTransport
    case unsupportedVersion
    /// A `watch` reader stopped keeping up, or the compositor lost events it
    /// could not send: the stream ends rather than stall the session.
    case watchOverflow
    /// The compositor that served the stream exited.
    case ownerRestarted
}

package struct ControlFailure: Error, Codable, Equatable, Sendable {
    package var code: ControlErrorCode
    package var message: String

    package init(code: ControlErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

package struct ControlOwnerAvailability: Codable, Equatable, Sendable {
    package var available: Bool
    package var version: String?

    package init(available: Bool, version: String? = nil) {
        self.available = available
        self.version = version
    }
}

package struct ControlVersionInfo: Codable, Equatable, Sendable {
    package var controlProtocolVersion: UInt16
    package var configurationService: ControlOwnerAvailability
    package var renderServer: ControlOwnerAvailability

    package init(
        controlProtocolVersion: UInt16 = ControlProtocolVersion.current,
        configurationService: ControlOwnerAvailability,
        renderServer: ControlOwnerAvailability
    ) {
        self.controlProtocolVersion = controlProtocolVersion
        self.configurationService = configurationService
        self.renderServer = renderServer
    }
}

package struct ControlConfigurationSnapshot: Codable, Equatable, Sendable {
    package var canonicalSource: String
    package var configuredEpochHigh: UInt64
    package var configuredEpochLow: UInt64
    package var configuredGeneration: UInt64
    package var renderServerAppliedGeneration: UInt64?

    package init(
        canonicalSource: String,
        configuredEpochHigh: UInt64,
        configuredEpochLow: UInt64,
        configuredGeneration: UInt64,
        renderServerAppliedGeneration: UInt64?
    ) {
        self.canonicalSource = canonicalSource
        self.configuredEpochHigh = configuredEpochHigh
        self.configuredEpochLow = configuredEpochLow
        self.configuredGeneration = configuredGeneration
        self.renderServerAppliedGeneration = renderServerAppliedGeneration
    }
}

package struct ControlOutputSnapshot: Codable, Equatable, Sendable {
    package var outputs: [ControlOutput]
    package var appliedConfigurationGeneration: UInt64

    package init(
        outputs: [ControlOutput],
        appliedConfigurationGeneration: UInt64
    ) {
        self.outputs = outputs
        self.appliedConfigurationGeneration = appliedConfigurationGeneration
    }
}

package struct ControlBindingSnapshot: Codable, Equatable, Sendable {
    package var binds: [KeyBind]
    package var appliedConfigurationGeneration: UInt64

    package init(
        binds: [KeyBind],
        appliedConfigurationGeneration: UInt64
    ) {
        self.binds = binds
        self.appliedConfigurationGeneration = appliedConfigurationGeneration
    }
}

package enum ControlResponse: Codable, Equatable, Sendable {
    case version(ControlVersionInfo)
    case accepted
    case completed
    case configuration(ControlConfigurationSnapshot)
    case validation([String])
    case outputs(ControlOutputSnapshot)
    case binds(ControlBindingSnapshot)
    case windows([ControlWindow])
    case frames([ControlOutputFrames])
    /// The `watch` stream started: the compositor streams for it, and every
    /// session event from here on follows on the connection.
    case watching
    case event(ControlEvent)
    case capture(ControlCapture)
    /// The `record` stream started. Its ring is the packet's one descriptor;
    /// `recorded-frame` responses follow on the connection.
    case recording(ControlRecording)
    /// A frame the recording copied into its ring.
    case recordedFrame(ControlRecordedFrame)
    /// The application started, in the unit named.
    case launched(ControlLaunched)
    case error(ControlFailure)

    private enum CodingKeys: String, CodingKey {
        case response
        case launched
        case version
        case configuration
        case diagnostics
        case outputs
        case binds
        case windows
        case frames
        case event
        case capture
        case recording
        case frame
        case errorCode
        case message
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .response)
        switch name {
        case "accepted": self = .accepted
        case "completed": self = .completed
        case "version":
            self = .version(
                try container.decode(
                    ControlVersionInfo.self, forKey: .version))
        case "configuration":
            self = .configuration(
                try container.decode(
                    ControlConfigurationSnapshot.self,
                    forKey: .configuration))
        case "validation":
            self = .validation(
                try container.decode(
                    [String].self, forKey: .diagnostics))
        case "outputs":
            self = .outputs(
                try container.decode(
                    ControlOutputSnapshot.self, forKey: .outputs))
        case "binds":
            self = .binds(
                try container.decode(
                    ControlBindingSnapshot.self, forKey: .binds))
        case "windows":
            self = .windows(try container.decode([ControlWindow].self, forKey: .windows))
        case "frames":
            self = .frames(try container.decode([ControlOutputFrames].self, forKey: .frames))
        case "watching": self = .watching
        case "event":
            self = .event(try container.decode(ControlEvent.self, forKey: .event))
        case "capture":
            self = .capture(try container.decode(ControlCapture.self, forKey: .capture))
        case "launched":
            self = .launched(try container.decode(ControlLaunched.self, forKey: .launched))
        case "recording":
            self = .recording(try container.decode(ControlRecording.self, forKey: .recording))
        case "recorded-frame":
            self = .recordedFrame(try container.decode(ControlRecordedFrame.self, forKey: .frame))
        case "error":
            self = .error(
                ControlFailure(
                    code: try container.decode(
                        ControlErrorCode.self, forKey: .errorCode),
                    message: try container.decode(
                        String.self, forKey: .message)))
        default:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath + [CodingKeys.response],
                    debugDescription: "unknown response '\(name)'"))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .accepted:
            try container.encode("accepted", forKey: .response)
        case .completed:
            try container.encode("completed", forKey: .response)
        case .version(let value):
            try container.encode("version", forKey: .response)
            try container.encode(value, forKey: .version)
        case .configuration(let value):
            try container.encode("configuration", forKey: .response)
            try container.encode(value, forKey: .configuration)
        case .validation(let diagnostics):
            try container.encode("validation", forKey: .response)
            try container.encode(diagnostics, forKey: .diagnostics)
        case .outputs(let value):
            try container.encode("outputs", forKey: .response)
            try container.encode(value, forKey: .outputs)
        case .binds(let value):
            try container.encode("binds", forKey: .response)
            try container.encode(value, forKey: .binds)
        case .windows(let value):
            try container.encode("windows", forKey: .response)
            try container.encode(value, forKey: .windows)
        case .frames(let value):
            try container.encode("frames", forKey: .response)
            try container.encode(value, forKey: .frames)
        case .watching:
            try container.encode("watching", forKey: .response)
        case .event(let value):
            try container.encode("event", forKey: .response)
            try container.encode(value, forKey: .event)
        case .launched(let value):
            try container.encode("launched", forKey: .response)
            try container.encode(value, forKey: .launched)
        case .capture(let value):
            try container.encode("capture", forKey: .response)
            try container.encode(value, forKey: .capture)
        case .recording(let value):
            try container.encode("recording", forKey: .response)
            try container.encode(value, forKey: .recording)
        case .recordedFrame(let value):
            try container.encode("recorded-frame", forKey: .response)
            try container.encode(value, forKey: .frame)
        case .error(let failure):
            try container.encode("error", forKey: .response)
            try container.encode(failure.code, forKey: .errorCode)
            try container.encode(failure.message, forKey: .message)
        }
    }
}

package enum ControlCoding {
    package static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    package static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    package static func packet(_ value: some Encodable) throws -> [UInt8] {
        [UInt8](try encoder().encode(value))
    }
}
