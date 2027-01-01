import Foundation

/// Image files for the test run. Each holds a PNG's header and nothing more,
/// which is all the request pipeline reads: decoding is the renderer's, and
/// the test registrars never decode.
enum ImageFixtures {
    private static let directory: String = {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "bitmeadow-image-fixtures-\(ProcessInfo.processInfo.processIdentifier)"
            )
            .path
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }()

    /// The path of a `width` by `height` PNG named `name`, written on first use.
    static func png(_ name: String, width: Int = 16, height: Int = 16) -> String {
        let path = directory + "/" + name
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            _ = FileManager.default.createFile(
                atPath: path, contents: Data(pngHeader(width: width, height: height)))
        }
        return path
    }

    /// A PNG signature and `IHDR` chunk stating `width` and `height`.
    static func pngHeader(width: Int, height: Int) -> [UInt8] {
        func bigEndian(_ value: Int) -> [UInt8] {
            [
                UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF),
                UInt8(value & 0xFF),
            ]
        }
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + bigEndian(13)
            + Array("IHDR".utf8) + bigEndian(width) + bigEndian(height) + [8, 6, 0, 0, 0]
            + [0, 0, 0, 0]
    }
}
