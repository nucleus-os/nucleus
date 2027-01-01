import Foundation

/// Small distinct PNG files, written before the window opens so that no
/// frame pays for making them, and kept for the next run.
package enum RowImage {
    package static func write(count: Int) -> [String] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmeadow-scrolling-list")
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (0..<count).map { index in
            let file = directory.appendingPathComponent("\(index).png")
            if !FileManager.default.fileExists(atPath: file.path) {
                try! png(index).write(to: file, options: .atomic)
            }
            return file.path
        }
    }

    /// A 96 by 96 gradient of muted colors that `index` names.
    private static func png(_ index: Int) -> Data {
        let side = 96
        var raw: [UInt8] = []
        raw.reserveCapacity(side * (side * 3 + 1))
        for y in 0..<side {
            raw.append(0)
            for x in 0..<side {
                raw.append(UInt8(48 + (index & 15) + x / 8))
                raw.append(UInt8(48 + (index >> 4 & 15) + y / 8))
                raw.append(UInt8(56 + (index >> 8 & 15)))
            }
        }
        func big(_ value: Int) -> [UInt8] {
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        }
        var file: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
        func chunk(_ type: String, _ body: [UInt8]) {
            let content = Array(type.utf8) + body
            file += big(body.count) + content + big(Int(crc(content)))
        }
        chunk("IHDR", big(side) + big(side) + [8, 2, 0, 0, 0])
        // One stored block holds the whole image: under 64 KiB.
        let length = raw.count
        let low = UInt8(length & 255)
        let high = UInt8(length >> 8)
        var (a, b) = (1, 0)
        for byte in raw {
            a = (a + Int(byte)) % 65_521
            b = (b + a) % 65_521
        }
        chunk("IDAT", [0x78, 0x01, 1, low, high, ~low, ~high] + raw + big(b << 16 | a))
        chunk("IEND", [])
        return Data(file)
    }

    private static func crc(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(~UInt32(0)) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in
                value & 1 == 1 ? value >> 1 ^ 0xedb8_8320 : value >> 1
            }
        }
    }
}
