import Foundation

/// Deterministic codec for a complete resolved `BitmeadowConfiguration`.
///
/// The encoding is JSON with snake_case keys in sorted order, so equal
/// configurations encode to identical bytes.
public enum BitmeadowConfigSnapshotCodec {
    /// Encodes `configuration` as snake_case JSON with sorted keys.
    public static func encode(
        _ configuration: BitmeadowConfiguration
    ) throws -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return [UInt8](try encoder.encode(configuration))
    }

    /// Decodes a configuration that `encode(_:)` produced. Throws when the
    /// bytes are not a complete configuration.
    public static func decode(
        _ bytes: some Collection<UInt8>
    ) throws -> BitmeadowConfiguration {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(
            BitmeadowConfiguration.self,
            from: Data(bytes))
    }
}

/// Stable deterministic codec for owner-specific resolved projections.
public enum BitmeadowConfigProjectionCodec {
    /// Encodes `projection` as snake_case JSON with sorted keys, so equal
    /// values encode to identical bytes.
    public static func encode<Value: Encodable>(
        _ projection: Value
    ) throws -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return [UInt8](try encoder.encode(projection))
    }

    /// Decodes a value of `type` from bytes that `encode(_:)` produced.
    public static func decode<Value: Decodable>(
        _ type: Value.Type,
        from bytes: some Collection<UInt8>
    ) throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: Data(bytes))
    }
}
