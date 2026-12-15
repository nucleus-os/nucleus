import Glibc
internal import NucleusIPCTransport
public import NucleusSessionMessages

extension SessionConfiguration {
    public static func inherited(
        arguments: [String] = CommandLine.arguments
    ) throws -> SessionConfiguration {
        let indices = arguments.indices.filter {
            arguments[$0] == descriptorArgument
        }
        guard !indices.isEmpty else {
            return .defaults
        }
        guard indices.count == 1, let index = indices.first else {
            throw SessionConfigurationFailure.invalidDescriptor("<duplicate>")
        }
        guard
            arguments.indices.contains(index + 1),
            let descriptor = Int32(arguments[index + 1]),
            descriptor >= 3
        else {
            let value =
                arguments.indices.contains(index + 1)
                ? arguments[index + 1]
                : "<missing>"
            throw SessionConfigurationFailure.invalidDescriptor(value)
        }
        defer { _ = close(descriptor) }
        let encoded: [UInt8]
        do {
            encoded = try SessionChannel.receive(
                from: descriptor,
                maximumBytes: maximumEncodedSize)
        } catch let error as IPCTransportError {
            throw SessionConfigurationFailure.transportFailed(
                String(describing: error))
        }
        return try SessionConfiguration(encoded: encoded)
    }
}
