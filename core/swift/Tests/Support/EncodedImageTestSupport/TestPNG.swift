/// PNG files built in memory for decode tests.
///
/// Tests encode their own PNGs rather than shipping fixtures: the interesting
/// inputs are pixel patterns and color tags chosen to make a defect visible,
/// and a checked-in binary would hide what it contains.
package enum TestPNG {
    /// An `iCCP` chunk tagging a PNG as Display P3.
    package static let displayP3: (String, [UInt8]) = (
        "iCCP", Array("Display P3".utf8) + [0, 0] + zlib(displayP3Profile())
    )

    /// Encode RGBA8888 pixels as a PNG, with `ancillary` chunks before its
    /// pixels. The zlib stream uses stored (uncompressed) deflate blocks:
    /// valid, trivially correct, and size is irrelevant here.
    package static func encode(
        width: Int, height: Int, rgba: [UInt8], ancillary: [(String, [UInt8])] = []
    ) -> [UInt8] {
        var raw: [UInt8] = []
        raw.reserveCapacity(height * (1 + width * 4))
        for row in 0..<height {
            raw.append(0)  // filter: none
            raw.append(contentsOf: rgba[(row * width * 4)..<((row + 1) * width * 4)])
        }

        let header =
            beBytes(UInt32(width)) + beBytes(UInt32(height))
            + [8, 6, 0, 0, 0]  // 8-bit, RGBA, deflate, no filter, no interlace
        var png: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        png += chunk("IHDR", header)
        for (type, payload) in ancillary { png += chunk(type, payload) }
        png += chunk("IDAT", zlib(raw))
        png += chunk("IEND", [])
        return png
    }

    /// `width` × `height` RGBA8888 pixels of one opaque color.
    package static func solid(width: Int, height: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8)
        -> [UInt8]
    {
        Array([[UInt8]](repeating: [r, g, b, 255], count: width * height).joined())
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return (b << 16) | a
    }

    private static func beBytes(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF),
            UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF),
        ]
    }

    private static func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let tagged = Array(type.utf8) + payload
        return beBytes(UInt32(payload.count)) + tagged + beBytes(crc32(tagged))
    }

    /// `raw` as a zlib stream of stored deflate blocks.
    private static func zlib(_ raw: [UInt8]) -> [UInt8] {
        var zlib: [UInt8] = [0x78, 0x01]
        var offset = 0
        repeat {
            let count = min(65535, raw.count - offset)
            let isFinal = offset + count >= raw.count
            zlib.append(isFinal ? 1 : 0)
            zlib.append(contentsOf: [UInt8(count & 0xFF), UInt8(count >> 8 & 0xFF)])
            let inverted = ~UInt16(count)
            zlib.append(contentsOf: [UInt8(inverted & 0xFF), UInt8(inverted >> 8 & 0xFF)])
            zlib.append(contentsOf: raw[offset..<(offset + count)])
            offset += count
        } while offset < raw.count
        zlib.append(contentsOf: beBytes(adler32(raw)))
        return zlib
    }

    /// A Display P3 ICC profile: matrix/TRC, the P3-D65 colorants adapted to
    /// the D50 connection space, and the sRGB curve as a parametric curve.
    private static func displayP3Profile() -> [UInt8] {
        func fixed(_ value: Double) -> [UInt8] {
            beBytes(UInt32(bitPattern: Int32((value * 65536).rounded())))
        }
        func xyz(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
            Array("XYZ ".utf8) + [0, 0, 0, 0] + fixed(x) + fixed(y) + fixed(z)
        }
        let curve: [UInt8] =
            Array("para".utf8) + [0, 0, 0, 0, 0, 3, 0, 0]
            + fixed(2.4) + fixed(1 / 1.055) + fixed(0.055 / 1.055) + fixed(1 / 12.92)
            + fixed(0.04045)
        let elements: [(String, [UInt8])] = [
            ("rXYZ", xyz(0.515102, 0.241182, -0.00104941)),
            ("gXYZ", xyz(0.291965, 0.692236, 0.0418818)),
            ("bXYZ", xyz(0.157153, 0.0665819, 0.784378)),
            ("wtpt", xyz(0.9642, 1.0, 0.8249)),
            ("rTRC", curve), ("gTRC", curve), ("bTRC", curve),
        ]
        var offset = 128 + 4 + elements.count * 12
        var table = beBytes(UInt32(elements.count))
        var data: [UInt8] = []
        for (signature, element) in elements {
            table +=
                Array(signature.utf8) + beBytes(UInt32(offset)) + beBytes(UInt32(element.count))
            data += element
            offset += element.count
        }
        let size = 128 + table.count + data.count
        var header = beBytes(UInt32(size)) + [0, 0, 0, 0] + [0x02, 0x10, 0, 0]
        header += Array("mntrRGB XYZ ".utf8) + [UInt8](repeating: 0, count: 12)
        header += Array("acsp".utf8) + [UInt8](repeating: 0, count: 28)
        header += fixed(0.9642) + fixed(1.0) + fixed(0.8249)
        header += [UInt8](repeating: 0, count: 128 - header.count)
        return header + table + data
    }
}
