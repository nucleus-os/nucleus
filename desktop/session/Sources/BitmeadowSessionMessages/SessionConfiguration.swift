/// Why a session configuration could not be made, encoded, or read.
public enum SessionConfigurationFailure: Error, CustomStringConvertible {
    case invalidScale
    /// A display or render device path, named here, is not absolute or
    /// holds a NUL byte.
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
            "DRM device path '\(path)' must be absolute, without NUL bytes"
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
        "--bitmeadow-session-configuration-fd"
    /// The argument that has a compositor clear the color programs one that
    /// died left on the session's displays, and exit without showing anything.
    package static let clearDisplayColorArgument = "--clear-display-color"
    /// The argument that has a compositor start locked: it replaces one that
    /// died while the session was locked.
    package static let sessionLockedArgument = "--session-locked"
    public static let defaults = try! SessionConfiguration()
    /// The seat a session runs on when none is named.
    public static let defaultSeat = "seat0"

    private static let magic: UInt32 = 0x4E_55_43_46
    private static let version: UInt16 = 4
    /// Magic, version, flags, scale, and one length per string field.
    private static let fixedSize = 16 + 4 * stringFieldCount
    private static let stringFieldCount = 5
    package static let maximumEncodedSize = 64 * 1024

    public let outputScale: Double
    public let enableVulkanValidation: Bool
    public let traceProtocol: Bool
    public let traceDrmDemand: Bool
    /// The DRM primary nodes of the display devices the session drives, or
    /// none to drive every display device of its seat.
    public let displayDevicePaths: [String]
    /// The DRM render node of the GPU that renders for display devices
    /// without a GPU of their own, such as a virtual display or a USB dock,
    /// or nil to take the boot GPU among those driving a display. Every
    /// other display renders on the GPU that drives it, and a session
    /// without such a display device refuses one named here.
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
        displayDevicePaths: [String] = [],
        renderDevicePath: String? = nil,
        seat: String = SessionConfiguration.defaultSeat,
        wallpaperPath: String? = nil,
        xwaylandExecutablePath: String? = nil
    ) throws {
        guard outputScale.isFinite, outputScale > 0 else {
            throw SessionConfigurationFailure.invalidScale
        }
        for path in displayDevicePaths
        where !path.hasPrefix("/") || path.utf8.contains(0) {
            throw SessionConfigurationFailure.invalidDevicePath(path)
        }
        if let renderDevicePath, !renderDevicePath.isEmpty,
            !renderDevicePath.hasPrefix("/") || renderDevicePath.utf8.contains(0)
        {
            throw SessionConfigurationFailure.invalidDevicePath(renderDevicePath)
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
        self.displayDevicePaths = displayDevicePaths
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

    /// The string fields in wire order; an absent one is empty. The display
    /// devices share one field, NUL-separated, a byte no path holds.
    private var stringFields: [[UInt8]] {
        [
            displayDevicePaths.joined(separator: "\0"), renderDevicePath, seat, wallpaperPath,
            xwaylandExecutablePath,
        ]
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
            displayDevicePaths: strings[0].isEmpty
                ? []
                : strings[0].split(separator: "\0", omittingEmptySubsequences: false).map(
                    String.init),
            renderDevicePath: strings[1],
            seat: strings[2],
            wallpaperPath: strings[3],
            xwaylandExecutablePath: strings[4])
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
