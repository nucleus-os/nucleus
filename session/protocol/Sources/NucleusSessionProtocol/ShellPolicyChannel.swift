import Foundation
public import NucleusSessionMessages
internal import NucleusIPCTransport

public enum ShellPolicyChannelFailure: Error, CustomStringConvertible {
    case invalidDescriptor(String)
    case invalidProtocolVersion(UInt16)
    case invalidAttachment

    public var description: String {
        switch self {
        case .invalidDescriptor(let value):
            "invalid shell policy descriptor '\(value)'"
        case .invalidProtocolVersion(let version):
            "unsupported shell policy protocol version \(version)"
        case .invalidAttachment:
            "shell session attachment must carry policy and Wayland endpoints"
        }
    }
}

/// One private, supervisor-provisioned shell-policy endpoint.
public final class ShellPolicyChannel: @unchecked Sendable {
    public static let descriptorArgument =
        "--nucleus-shell-policy-fd"
    public static let maximumMessageBytes = 256 * 1024

    private let connection: PacketConnection

    public var fileDescriptor: Int32 { connection.fileDescriptor }

    public init(owning descriptor: Int32) {
        connection = PacketConnection(owning: descriptor)
    }

    public init(borrowing descriptor: Int32) {
        connection = PacketConnection(borrowing: descriptor)
    }

    public static func inherited(
        arguments: [String] = CommandLine.arguments
    ) throws -> ShellPolicyChannel? {
        let indices = arguments.indices.filter {
            arguments[$0] == descriptorArgument
        }
        guard !indices.isEmpty else { return nil }
        guard indices.count == 1, let index = indices.first else {
            throw ShellPolicyChannelFailure.invalidDescriptor("<duplicate>")
        }
        guard arguments.indices.contains(index + 1),
            let descriptor = Int32(arguments[index + 1]),
            descriptor >= 3
        else {
            throw ShellPolicyChannelFailure.invalidDescriptor(
                arguments.indices.contains(index + 1)
                    ? arguments[index + 1] : "<missing>")
        }
        return ShellPolicyChannel(owning: descriptor)
    }

    public func send(_ request: ShellPolicyRequest) throws {
        try sendValue(request)
    }

    public func send(_ publication: ShellPolicyPublication) throws {
        try sendValue(publication)
    }

    public func receiveRequest() throws -> ShellPolicyRequest {
        let value: ShellPolicyRequest = try receiveValue()
        guard value.protocolVersion == SessionProtocolVersion.current else {
            throw ShellPolicyChannelFailure.invalidProtocolVersion(
                value.protocolVersion)
        }
        return value
    }

    public func receivePublication() throws -> ShellPolicyPublication {
        let value: ShellPolicyPublication = try receiveValue()
        guard value.protocolVersion == SessionProtocolVersion.current else {
            throw ShellPolicyChannelFailure.invalidProtocolVersion(
                value.protocolVersion)
        }
        return value
    }

    private func sendValue(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        try connection.send(encoder.encode(value))
    }

    private func receiveValue<Value: Decodable>() throws -> Value {
        let packet = try connection.receive(
            maximumBytes: Self.maximumMessageBytes,
            maximumDescriptors: 0)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Value.self, from: Data(packet.bytes))
    }
}

package struct ShellSessionAttachment: ~Copyable, Sendable {
    fileprivate let policy: OwnedFileDescriptor
    fileprivate let wayland: OwnedFileDescriptor

    /// Transfers both endpoints together. The caller owns the Wayland descriptor.
    package consuming func takeEndpoints() -> (policy: ShellPolicyChannel, wayland: Int32) {
        (ShellPolicyChannel(owning: policy.take()), wayland.take())
    }
}

/// Supervisor-to-compositor transfer of the private endpoints for one shell
/// generation.
package final class ShellPolicyAttachmentChannel: @unchecked Sendable {
    package static let descriptorArgument =
        "--nucleus-shell-policy-attachment-fd"

    private let connection: PacketConnection

    package var fileDescriptor: Int32 { connection.fileDescriptor }

    package init(owning descriptor: Int32) {
        connection = PacketConnection(owning: descriptor)
    }

    package init(borrowing descriptor: Int32) {
        connection = PacketConnection(borrowing: descriptor)
    }

    package static func inherited(
        arguments: [String] = CommandLine.arguments
    ) throws -> ShellPolicyAttachmentChannel? {
        let indices = arguments.indices.filter {
            arguments[$0] == descriptorArgument
        }
        guard !indices.isEmpty else { return nil }
        guard indices.count == 1, let index = indices.first else {
            throw ShellPolicyChannelFailure.invalidDescriptor("<duplicate>")
        }
        guard arguments.indices.contains(index + 1),
            let descriptor = Int32(arguments[index + 1]),
            descriptor >= 3
        else {
            throw ShellPolicyChannelFailure.invalidDescriptor(
                arguments.indices.contains(index + 1)
                    ? arguments[index + 1] : "<missing>")
        }
        return ShellPolicyAttachmentChannel(owning: descriptor)
    }

    package func send(
        policyDescriptor: Int32,
        waylandDescriptor: Int32
    ) throws {
        try connection.send(
            [UInt8](repeating: 0, count: 1),
            descriptors: [policyDescriptor, waylandDescriptor])
    }

    package func receive() throws -> ShellSessionAttachment {
        let packet = try connection.receive(
            maximumBytes: 1,
            maximumDescriptors: 2)
        guard packet.bytes == [0], packet.descriptors.count == 2 else {
            throw ShellPolicyChannelFailure.invalidAttachment
        }
        return ShellSessionAttachment(
            policy: packet.descriptors[0],
            wayland: packet.descriptors[1])
    }
}
