import Foundation
import Glibc
package import NucleusControlProtocol
package import NucleusControlTransport
import NucleusIPCTransport

package enum ControlSocket {
    package static let environmentVariable = "NUCLEUS_CONTROL_SOCKET"
    package static let elevatedCapabilityDescriptorArgument =
        "--nucleus-shell-control-capability-fd"

    /// The session's control socket: `NUCLEUS_CONTROL_SOCKET` when set; inside
    /// a session, `control.sock` in the runtime directory the session gives
    /// its children; outside one, the session `NUCLEUS_SESSION_ID` names under
    /// `XDG_RUNTIME_DIR`. Nil when none of these is set.
    package static func defaultPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        func value(_ name: String) -> String? {
            environment[name].flatMap { $0.isEmpty ? nil : $0 }
        }
        if let explicit = value(environmentVariable) { return explicit }
        if let runtime = value("NUCLEUS_SESSION_RUNTIME_DIR") {
            return runtime + "/control.sock"
        }
        guard let runtimeDirectory = value("XDG_RUNTIME_DIR"),
            let sessionID = value("NUCLEUS_SESSION_ID")
        else { return nil }
        return "\(runtimeDirectory)/nucleus-\(sessionID)/control.sock"
    }
}

package enum ControlClientError: Error, Equatable, Sendable {
    case noSocketPath
    case socketPathTooLong(String)
    case cannotConnect(path: String, errno: Int32)
    case transportFailed(String)
    case malformedResponse(String)
    case protocolFailure(ControlProtocolError)

    package var message: String {
        switch self {
        case .noSocketPath:
            "no control socket path; run inside a session, or set "
                + "\(ControlSocket.environmentVariable), or NUCLEUS_SESSION_ID to the session's ID"
        case .socketPathTooLong(let path):
            "control socket path is too long for a unix socket: \(path)"
        case .cannotConnect(let path, let code):
            "cannot connect to \(path): \(systemMessage(code))"
        case .transportFailed(let detail):
            "control transport failed: \(detail)"
        case .malformedResponse(let detail):
            "malformed response: \(detail)"
        case .protocolFailure(let failure):
            "control protocol failure: \(failure)"
        }
    }
}

/// A blocking client. Each request opens a fresh `SOCK_SEQPACKET`
/// connection: most exchange one request packet for one correlated response
/// packet, a capture's response carries its pixels as a sealed memfd, and a
/// watch keeps the connection open for the session's events.
package struct ControlClient: Sendable {
    package static let maximumPacketBytes = PacketConnection.defaultMaximumPacketBytes

    private let path: String
    private let requestID: ControlRequestID

    package init(
        path: String,
        requestID: ControlRequestID = ControlRequestID(rawValue: 1)
    ) {
        self.path = path
        self.requestID = requestID
    }

    package init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        requestID: ControlRequestID = ControlRequestID(rawValue: 1)
    ) throws(ControlClientError) {
        guard let path = ControlSocket.defaultPath(environment: environment)
        else { throw .noSocketPath }
        self.init(path: path, requestID: requestID)
    }

    package func send(
        _ request: ControlRequest,
        capabilityDescriptor: Int32? = nil
    ) throws(ControlClientError) -> ControlResponse {
        let connection = try open(request, capabilityDescriptor: capabilityDescriptor)
        return try receive(on: connection).response
    }

    /// Capture `request`'s output: the capture's description and its pixels,
    /// or the session's error response.
    package func capture(
        _ request: ControlCaptureRequest
    ) throws(ControlClientError) -> Result<(ControlCapture, [UInt8]), ControlFailure> {
        let connection = try open(.capture(request), capabilityDescriptor: nil)
        let (response, descriptors) = try receive(on: connection, maximumDescriptors: 1)
        switch response {
        case .capture(let capture):
            guard let memory = descriptors.first else {
                throw .malformedResponse("capture response carried no pixels")
            }
            let length = Int(capture.stride) * Int(capture.height)
            var pixels = [UInt8](repeating: 0, count: length)
            var read = 0
            while read < length {
                let result = pixels.withUnsafeMutableBytes {
                    unsafe pread(
                        memory.rawValue, $0.baseAddress! + read, length - read, off_t(read))
                }
                guard result > 0 else {
                    throw .malformedResponse("capture pixels end after \(read) of \(length) bytes")
                }
                read += result
            }
            return .success((capture, pixels))
        case .error(let failure):
            return .failure(failure)
        default:
            throw .malformedResponse("expected a capture, got \(response)")
        }
    }

    /// Stream the session's events to `onEvent` until it returns false, or
    /// until the session ends the stream, whose failure this returns.
    /// `onWatching` runs once the stream started: every session event after
    /// that reaches `onEvent`.
    package func watch(
        _ watch: ControlWatch,
        onWatching: () -> Void = {},
        onEvent: (ControlEvent) -> Bool
    ) throws(ControlClientError) -> ControlFailure? {
        let connection = try open(.watch(watch), capabilityDescriptor: nil)
        switch try receive(on: connection).response {
        case .watching:
            onWatching()
        case .error(let failure):
            return failure
        case let other:
            throw .malformedResponse("expected watching, got \(other)")
        }
        while true {
            switch try receive(on: connection).response {
            case .event(let event):
                guard onEvent(event) else { return nil }
            case .error(let failure):
                return failure
            case let other:
                throw .malformedResponse("expected an event, got \(other)")
            }
        }
    }

    /// Record `request`'s output: `onFrame` gets each recorded frame with
    /// the ring that holds it, and the slot returns to the compositor when it
    /// returns. Recording stops when `onFrame` returns false or when
    /// `shouldContinue`, asked at least every `pollMilliseconds` while no
    /// frame arrives, returns false; it returns the session's failure when
    /// the session ends it. `onStarted` runs once with the ring.
    package func record(
        _ request: ControlRecordRequest,
        pollMilliseconds: Int32 = 100,
        shouldContinue: () -> Bool = { true },
        onStarted: (ControlRecordingRing) -> Void = { _ in },
        onFrame: (ControlRecordedFrame, ControlRecordingRing) -> Bool
    ) throws(ControlClientError) -> ControlFailure? {
        let connection = try open(.record(request), capabilityDescriptor: nil)
        let (response, descriptors) = try receive(on: connection, maximumDescriptors: 1)
        let ring: ControlRecordingRing
        switch response {
        case .recording(let recording):
            guard let descriptor = descriptors.first,
                let mapped = ControlRecordingRing(
                    recording: recording, descriptor: descriptor.rawValue)
            else { throw .malformedResponse("the recording's ring did not map") }
            ring = mapped
        case .error(let failure):
            return failure
        case let other:
            throw .malformedResponse("expected a recording, got \(other)")
        }
        onStarted(ring)
        while true {
            var ready = pollfd(fd: connection.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let polled = unsafe poll(&ready, 1, pollMilliseconds)
            guard shouldContinue() else { return nil }
            if polled < 0 {
                if errno == EINTR { continue }
                throw .transportFailed("poll: \(systemMessage(errno))")
            }
            guard polled > 0 else { continue }
            switch try receive(on: connection).response {
            case .recordedFrame(let frame):
                guard frame.slot < ring.recording.slots else {
                    throw .malformedResponse(
                        "frame in slot \(frame.slot) of \(ring.recording.slots)")
                }
                let more = onFrame(frame, ring)
                ring.release(frame.slot)
                guard more else { return nil }
            case .error(let failure):
                return failure
            case let other:
                throw .malformedResponse("expected a recorded frame, got \(other)")
            }
        }
    }

    private func open(
        _ request: ControlRequest,
        capabilityDescriptor: Int32?
    ) throws(ControlClientError) -> PacketConnection {
        let connection: PacketConnection
        do {
            connection = try PacketConnection.connect(path: path)
        } catch let error as IPCTransportError {
            switch error {
            case .systemCall(_, let code) where code == ENAMETOOLONG:
                throw .socketPathTooLong(path)
            case .systemCall(_, let code):
                throw .cannotConnect(path: path, errno: code)
            default:
                throw .transportFailed("\(error)")
            }
        } catch {
            throw .transportFailed("\(error)")
        }
        do {
            try connection.send(
                ControlCoding.packet(
                    ControlRequestEnvelope(requestID: requestID, request: request)),
                descriptors: capabilityDescriptor.map { [$0] } ?? [])
        } catch {
            throw .transportFailed("\(error)")
        }
        return connection
    }

    private func receive(
        on connection: PacketConnection,
        maximumDescriptors: Int = 0
    ) throws(ControlClientError) -> (
        response: ControlResponse, descriptors: [OwnedFileDescriptor]
    ) {
        do {
            let packet = try connection.receive(
                maximumBytes: Self.maximumPacketBytes,
                maximumDescriptors: maximumDescriptors)
            let responseEnvelope = try ControlCoding.decoder().decode(
                ControlResponseEnvelope.self,
                from: Data(packet.bytes))
            guard
                responseEnvelope.protocolVersion
                    == ControlProtocolVersion.current
            else {
                throw ControlProtocolError.unsupportedVersion(
                    expected: ControlProtocolVersion.current,
                    actual: responseEnvelope.protocolVersion)
            }
            guard responseEnvelope.requestID == requestID else {
                throw ControlProtocolError.mismatchedRequestID(
                    expected: requestID,
                    actual: responseEnvelope.requestID)
            }
            return (responseEnvelope.response, packet.descriptors)
        } catch let error as ControlProtocolError {
            throw .protocolFailure(error)
        } catch let error as IPCTransportError {
            throw .transportFailed("\(error)")
        } catch {
            throw .malformedResponse("\(error)")
        }
    }
}

private func systemMessage(_ code: Int32) -> String {
    unsafe String(cString: strerror(code))
}
