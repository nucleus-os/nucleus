import Glibc
internal import NucleusIPCTransport

/// Why a session configuration could not be made, encoded, or read.
public enum SessionConfigurationFailure: Error, CustomStringConvertible {
    case invalidScale
    /// A display or render device path, named here, is not absolute.
    case invalidDevicePath(String)
    /// The named seat is not a udev seat name: `seat` followed by letters,
    /// digits, `-`, or `_`.
    case invalidSeat(String)
    case invalidExecutablePath
    case encodingTooLarge
    case invalidEncoding
    case invalidDescriptor(String)
    case transportFailed(String)

    public var description: String {
        switch self {
        case .invalidScale:
            "output scale must be positive and finite"
        case .invalidDevicePath(let path):
            "DRM device path '\(path)' must be absolute"
        case .invalidSeat(let seat):
            "seat '\(seat)' must be 'seat' followed by letters, digits, '-', or '_'"
        case .invalidExecutablePath:
            "Xwayland executable path must be absolute"
        case .encodingTooLarge:
            "session configuration exceeds the wire limit"
        case .invalidEncoding:
            "invalid session configuration encoding"
        case .invalidDescriptor(let value):
            "invalid session configuration descriptor '\(value)'"
        case .transportFailed(let error):
            "session configuration transport failed: \(error)"
        }
    }
}

/// Immutable launch configuration created once by the session entry point and
/// inherited by both native children over a private descriptor.
public struct SessionConfiguration: Sendable, Equatable {
    public static let descriptorArgument =
        "--nucleus-session-configuration-fd"
    public static let defaults = try! SessionConfiguration()
    /// The seat a session runs on when none is named.
    public static let defaultSeat = "seat0"

    private static let magic: UInt32 = 0x4E_55_43_46
    private static let version: UInt16 = 3
    /// Magic, version, flags, scale, and one length per string field.
    private static let fixedSize = 16 + 4 * stringFieldCount
    private static let stringFieldCount = 5
    private static let maximumEncodedSize = 64 * 1024

    public let outputScale: Double
    public let enableVulkanValidation: Bool
    public let traceProtocol: Bool
    public let traceDrmDemand: Bool
    /// The DRM primary node the compositor scans out on, or nil to choose the
    /// GPU driving a connected display.
    public let displayDevicePath: String?
    /// The DRM render node of the GPU the compositor renders on, or nil to
    /// render on the display device's own GPU. A display device without a
    /// render node, such as a virtual display, needs one named.
    public let renderDevicePath: String?
    /// The udev seat whose display and input devices the session takes.
    /// A seat other than ``defaultSeat`` is opened without logind: its udev
    /// rules grant the devices.
    public let seat: String
    public let wallpaperPath: String?
    public let xwaylandExecutablePath: String?

    public init(
        outputScale: Double = 1,
        enableVulkanValidation: Bool = false,
        traceProtocol: Bool = false,
        traceDrmDemand: Bool = false,
        displayDevicePath: String? = nil,
        renderDevicePath: String? = nil,
        seat: String = SessionConfiguration.defaultSeat,
        wallpaperPath: String? = nil,
        xwaylandExecutablePath: String? = nil
    ) throws {
        guard outputScale.isFinite, outputScale > 0 else {
            throw SessionConfigurationFailure.invalidScale
        }
        for path in [displayDevicePath, renderDevicePath].compactMap({ $0 })
        where !path.isEmpty && !path.hasPrefix("/") {
            throw SessionConfigurationFailure.invalidDevicePath(path)
        }
        guard Self.isSeatName(seat) else {
            throw SessionConfigurationFailure.invalidSeat(seat)
        }
        if let xwaylandExecutablePath, !xwaylandExecutablePath.isEmpty,
            !xwaylandExecutablePath.hasPrefix("/")
        {
            throw SessionConfigurationFailure.invalidExecutablePath
        }
        self.outputScale = outputScale
        self.enableVulkanValidation = enableVulkanValidation
        self.traceProtocol = traceProtocol
        self.traceDrmDemand = traceDrmDemand
        self.displayDevicePath = displayDevicePath.flatMap { $0.isEmpty ? nil : $0 }
        self.renderDevicePath = renderDevicePath.flatMap { $0.isEmpty ? nil : $0 }
        self.seat = seat
        self.wallpaperPath = wallpaperPath.flatMap { $0.isEmpty ? nil : $0 }
        self.xwaylandExecutablePath = xwaylandExecutablePath.flatMap {
            $0.isEmpty ? nil : $0
        }
        guard Self.fixedSize + stringFields.reduce(0, { $0 + $1.count }) <= Self.maximumEncodedSize
        else { throw SessionConfigurationFailure.encodingTooLarge }
    }

    /// udev names seats `seat` followed by letters, digits, `-`, and `_`.
    private static func isSeatName(_ name: String) -> Bool {
        name.hasPrefix("seat")
            && name.utf8.allSatisfy {
                ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A)
                    || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D || $0 == 0x5F
            }
    }

    /// The string fields in wire order; an absent one is empty.
    private var stringFields: [[UInt8]] {
        [displayDevicePath, renderDevicePath, seat, wallpaperPath, xwaylandExecutablePath]
            .map { Array(($0 ?? "").utf8) }
    }

    public var encoded: [UInt8] {
        let strings = stringFields
        var bytes = [UInt8](repeating: 0, count: Self.fixedSize)
        Self.store(Self.magic, in: &bytes, at: 0)
        Self.store(Self.version, in: &bytes, at: 4)
        var flags: UInt16 = 0
        if enableVulkanValidation { flags |= 1 << 0 }
        if traceProtocol { flags |= 1 << 1 }
        if traceDrmDemand { flags |= 1 << 2 }
        Self.store(flags, in: &bytes, at: 6)
        Self.store(outputScale.bitPattern, in: &bytes, at: 8)
        for (index, string) in strings.enumerated() {
            Self.store(UInt32(string.count), in: &bytes, at: 16 + 4 * index)
        }
        for string in strings { bytes += string }
        precondition(bytes.count <= Self.maximumEncodedSize)
        return bytes
    }

    public init(encoded bytes: [UInt8]) throws {
        guard bytes.count >= Self.fixedSize,
            bytes.count <= Self.maximumEncodedSize,
            Self.loadUInt32(bytes, at: 0) == Self.magic,
            Self.loadUInt16(bytes, at: 4) == Self.version,
            Self.loadUInt16(bytes, at: 6) & ~UInt16(0b111) == 0
        else { throw SessionConfigurationFailure.invalidEncoding }
        var strings: [String] = []
        var offset = Self.fixedSize
        for index in 0..<Self.stringFieldCount {
            let count = Int(Self.loadUInt32(bytes, at: 16 + 4 * index))
            guard count <= bytes.count - offset,
                let string = String(validating: bytes[offset..<(offset + count)], as: UTF8.self)
            else { throw SessionConfigurationFailure.invalidEncoding }
            strings.append(string)
            offset += count
        }
        guard offset == bytes.count else { throw SessionConfigurationFailure.invalidEncoding }
        let flags = Self.loadUInt16(bytes, at: 6)
        try self.init(
            outputScale: Double(bitPattern: Self.loadUInt64(bytes, at: 8)),
            enableVulkanValidation: flags & (1 << 0) != 0,
            traceProtocol: flags & (1 << 1) != 0,
            traceDrmDemand: flags & (1 << 2) != 0,
            displayDevicePath: strings[0],
            renderDevicePath: strings[1],
            seat: strings[2],
            wallpaperPath: strings[3],
            xwaylandExecutablePath: strings[4])
    }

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

    private static func store(
        _ value: UInt16,
        in bytes: inout [UInt8],
        at offset: Int
    ) {
        let littleEndian = value.littleEndian
        withUnsafeBytes(of: littleEndian) {
            unsafe bytes.replaceSubrange(
                offset..<(offset + $0.count), with: $0)
        }
    }

    private static func store(
        _ value: UInt32,
        in bytes: inout [UInt8],
        at offset: Int
    ) {
        let littleEndian = value.littleEndian
        withUnsafeBytes(of: littleEndian) {
            unsafe bytes.replaceSubrange(
                offset..<(offset + $0.count), with: $0)
        }
    }

    private static func store(
        _ value: UInt64,
        in bytes: inout [UInt8],
        at offset: Int
    ) {
        let littleEndian = value.littleEndian
        withUnsafeBytes(of: littleEndian) {
            unsafe bytes.replaceSubrange(
                offset..<(offset + $0.count), with: $0)
        }
    }

    private static func loadUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func loadUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }

    private static func loadUInt64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for byte in bytes[offset..<(offset + 8)].reversed() {
            value = value << 8 | UInt64(byte)
        }
        return value
    }
}
