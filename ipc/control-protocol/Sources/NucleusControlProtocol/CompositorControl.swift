import Foundation
import Glibc
package import NucleusIPCTransport

/// What the session sends the compositor over their control channel. Both
/// ends ship from the same build, so the channel carries the control
/// socket's own vocabulary and no version.
package enum CompositorControlInbound: Codable, Equatable, Sendable {
    /// A client's request, under the supervisor's identifier for it.
    case request(id: UInt64, ControlRequest)
    /// Stream events matching `watch` while any client watches; nil stops
    /// them. A newer subscription replaces the previous one.
    case subscribe(ControlWatch?)
    /// The client of the `record` request `id` closed its connection.
    case stopRecording(id: UInt64)
}

/// What the compositor sends the session.
package enum CompositorControlOutbound: Codable, Equatable, Sendable {
    /// The compositor is up: its version and the configuration it applied.
    case ready(version: String, appliedConfigurationGeneration: UInt64)
    /// The compositor applied the configuration generation.
    case configurationApplied(generation: UInt64)
    /// The compositor streams events for the subscription now: every event
    /// it sends after this one matches it.
    case subscribed(ControlWatch?)
    /// The answer to the request `id`. A `capture` response carries its
    /// pixels as the packet's one descriptor, and a `recording` its ring.
    case response(id: UInt64, ControlResponse)
    /// The recording the `record` request `id` started copied a frame.
    case recordedFrame(id: UInt64, ControlRecordedFrame)
    /// The recording the `record` request `id` started ended, and why.
    case recordingEnded(id: UInt64, ControlFailure)
    /// Events for the session's watchers, oldest first.
    case events([ControlEvent])
    /// The compositor could not send events without blocking and dropped
    /// them: every stream ends.
    case eventsLost
}

/// One end of the session's control channel to its compositor: a
/// `SOCK_SEQPACKET` socket the supervisor makes and the compositor inherits.
package final class CompositorControlChannel: @unchecked Sendable {
    package static let descriptorArgument = "--nucleus-compositor-control-fd"
    package static let maximumMessageBytes = PacketConnection.defaultMaximumPacketBytes

    private let connection: PacketConnection

    package var fileDescriptor: Int32 { connection.fileDescriptor }

    package init(owning descriptor: Int32) {
        connection = PacketConnection(owning: descriptor)
    }

    /// The channel the compositor inherited, named by `descriptorArgument`.
    package static func inherited(
        arguments: [String] = CommandLine.arguments
    ) throws(CompositorControlChannelFailure) -> CompositorControlChannel {
        guard let index = arguments.firstIndex(of: descriptorArgument),
            arguments.indices.contains(index + 1),
            let descriptor = Int32(arguments[index + 1]),
            descriptor >= 3
        else { throw .missingDescriptor }
        return CompositorControlChannel(owning: descriptor)
    }

    /// Stop sends from blocking: one that would block throws
    /// `IPCTransportError.systemCall` with `EAGAIN`.
    package func makeSendsNonblocking() -> Bool {
        let flags = fcntl(fileDescriptor, F_GETFL)
        return flags >= 0 && fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) == 0
    }

    package func send(_ value: some Encodable, descriptors: [Int32] = []) throws {
        try connection.send(ControlCoding.packet(value), descriptors: descriptors)
    }

    /// The next message and the descriptors it carried, which the caller owns.
    package func receive<Value: Decodable>(
        _ type: Value.Type
    ) throws -> (value: Value, descriptors: [OwnedFileDescriptor]) {
        let packet = try connection.receive(
            maximumBytes: Self.maximumMessageBytes, maximumDescriptors: 1)
        let value = try ControlCoding.decoder().decode(type, from: Data(packet.bytes))
        return (value, packet.descriptors)
    }
}

package enum CompositorControlChannelFailure: Error, Equatable, CustomStringConvertible {
    case missingDescriptor

    package var description: String {
        "the compositor control channel descriptor is missing; pass "
            + "\(CompositorControlChannel.descriptorArgument) <fd>"
    }
}
