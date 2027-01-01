import Glibc
public import BitmeadowSessionMessages

/// One capability-scoped packet channel inherited from the session supervisor.
public final class ConfigurationClientChannel {
    public static let descriptorArgument = "--bitmeadow-config-service-fd"

    private var descriptor: Int32

    public static func inherited(
        arguments: [String] = CommandLine.arguments
    ) throws -> ConfigurationClientChannel? {
        let indices = arguments.indices.filter {
            arguments[$0] == descriptorArgument
        }
        guard !indices.isEmpty else { return nil }
        guard indices.count == 1, let index = indices.first,
            arguments.indices.contains(index + 1),
            let descriptor = Int32(arguments[index + 1]),
            descriptor >= 3
        else {
            let value =
                indices.first.flatMap { index in
                    arguments.indices.contains(index + 1)
                        ? arguments[index + 1] : nil
                } ?? "<missing>"
            throw ConfigurationChannelFailure.invalidDescriptor(value)
        }
        return ConfigurationClientChannel(descriptor: descriptor)
    }

    public init(descriptor: Int32) {
        precondition(descriptor >= 0)
        self.descriptor = descriptor
    }

    deinit {
        if descriptor >= 0 { _ = close(descriptor) }
    }

    public var fileDescriptor: Int32 { descriptor }

    public func send(_ request: ConfigurationSubscriptionRequest) throws {
        let bytes = try ConfigurationSubscriptionCodec.encode(
            ConfigurationSubscriptionEnvelope(payload: request))
        try SessionChannel.send(bytes, to: descriptor)
    }

    public func receive() throws -> ConfigurationPublication {
        let bytes = try SessionChannel.receive(
            from: descriptor,
            maximumBytes: ConfigurationSubscriptionCodec.maximumMessageBytes)
        let envelope = try ConfigurationSubscriptionCodec.decode(
            ConfigurationPublication.self,
            from: bytes)
        guard envelope.protocolVersion == SessionProtocolVersion.current else {
            throw ConfigurationChannelFailure.invalidProtocolVersion(
                envelope.protocolVersion)
        }
        return envelope.payload
    }

    public func subscribe(
        as role: ConfigurationSubscriberRole
    ) throws -> ConfigurationPublication {
        try send(.subscribe(as: role))
        let publication = try receive()
        guard publication.kind == .snapshot else {
            throw ConfigurationChannelFailure.unexpectedPublication
        }
        return publication
    }

    public func acknowledge(
        _ publication: ConfigurationPublication
    ) throws {
        try send(
            .acknowledge(
                epoch: publication.epoch,
                generation: publication.generation))
        let response = try receive()
        guard response.kind == .accepted,
            response.epoch == publication.epoch,
            response.generation == publication.generation
        else {
            throw ConfigurationChannelFailure.unexpectedPublication
        }
    }
}
