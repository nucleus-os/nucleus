/// Grayscale JPEGs whose 8×8 blocks are each one value, built in memory.
///
/// A block of one value has only a DC coefficient, so the encoder is the
/// baseline format's skeleton: one quantization table of ones, the standard
/// luminance DC codes, and an AC table holding only end-of-block. Decoders
/// reproduce each block's value exactly.
package enum TestJPEG {
    /// Encode `width` × `height` pixels, both multiples of eight, where
    /// `value(blockX, blockY)` is the value of the block at that position.
    package static func encode(
        width: Int, height: Int, value: (Int, Int) -> UInt8,
        segments: [[UInt8]] = []
    ) -> [UInt8] {
        precondition(width % 8 == 0 && height % 8 == 0)
        var jpeg: [UInt8] = [0xFF, 0xD8]
        for segment in segments { jpeg += segment }
        jpeg += Self.segment(0xDB, [0] + [UInt8](repeating: 1, count: 64))
        jpeg += Self.segment(
            0xC0,
            [8] + be16(height) + be16(width) + [1, 1, 0x11, 0])
        jpeg += Self.segment(0xC4, [0x00] + dcCounts + Array(0...11))
        jpeg += Self.segment(0xC4, [0x10, 1] + [UInt8](repeating: 0, count: 15) + [0x00])
        jpeg += Self.segment(0xDA, [1, 1, 0x00, 0, 63, 0])

        let dcCodes = canonicalCodes(dcCounts)
        var bits = BitWriter()
        var previous = 0
        for blockY in 0..<(height / 8) {
            for blockX in 0..<(width / 8) {
                // A flat block's DC coefficient is eight times its level-shifted value.
                let dc = 8 * (Int(value(blockX, blockY)) - 128)
                let difference = dc - previous
                previous = dc
                let category =
                    difference == 0 ? 0 : Int.bitWidth - abs(difference).leadingZeroBitCount
                let code = dcCodes[category]
                bits.write(code.bits, count: code.length)
                if category > 0 {
                    let magnitude = difference > 0 ? difference : difference + (1 << category) - 1
                    bits.write(UInt32(magnitude), count: category)
                }
                bits.write(0, count: 1)  // end of block: the AC table's one code
            }
        }
        jpeg += bits.finish()
        jpeg += [0xFF, 0xD9]
        return jpeg
    }

    /// A marker segment: marker, length, payload.
    package static func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
        [0xFF, marker] + be16(payload.count + 2) + payload
    }

    /// The standard luminance DC table's code counts by length (ITU-T T.81 K.3).
    private static let dcCounts: [UInt8] = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]

    private static func canonicalCodes(_ counts: [UInt8]) -> [(bits: UInt32, length: Int)] {
        var codes: [(bits: UInt32, length: Int)] = []
        var code: UInt32 = 0
        for (index, count) in counts.enumerated() {
            for _ in 0..<count {
                codes.append((code, index + 1))
                code += 1
            }
            code <<= 1
        }
        return codes
    }

    private struct BitWriter {
        private var bytes: [UInt8] = []
        private var accumulator: UInt32 = 0
        private var pending = 0

        mutating func write(_ value: UInt32, count: Int) {
            for shift in stride(from: count - 1, through: 0, by: -1) {
                accumulator = accumulator << 1 | (value >> UInt32(shift) & 1)
                pending += 1
                if pending == 8 { flush() }
            }
        }

        mutating func finish() -> [UInt8] {
            while pending != 0 { write(1, count: 1) }
            return bytes
        }

        private mutating func flush() {
            let byte = UInt8(accumulator & 0xFF)
            bytes.append(byte)
            if byte == 0xFF { bytes.append(0) }
            accumulator = 0
            pending = 0
        }
    }
}

/// Ultra HDR JPEGs built in memory: an SDR base image, a gain map, and the
/// Adobe gain map metadata (`hdrgm`) and Multi-Picture Format directory that
/// tie them together.
package enum TestUltraHDR {
    /// A base image of one sRGB gray, and a quarter-size gain map that
    /// leaves the left half and brightens the right half by up to
    /// `2^boostStops`: a display with headroom `h` shows it brightened by
    /// `min(h, 2^boostStops)`. Dimensions are multiples of 32.
    package static func encode(
        width: Int, height: Int, gray: UInt8, boostStops: Int
    ) -> [UInt8] {
        let log2Boost = boostStops
        let gainMap = TestJPEG.encode(
            width: width / 4, height: height / 4,
            value: { blockX, _ in blockX * 8 < width / 8 ? 0 : 255 },
            segments: [
                xmp(
                    "<rdf:Description xmlns:hdrgm=\"http://ns.adobe.com/hdr-gain-map/1.0/\" "
                        + "hdrgm:Version=\"1.0\" hdrgm:GainMapMin=\"0\" "
                        + "hdrgm:GainMapMax=\"\(log2Boost)\" hdrgm:Gamma=\"1\" "
                        + "hdrgm:OffsetSDR=\"0\" hdrgm:OffsetHDR=\"0\" "
                        + "hdrgm:HDRCapacityMin=\"0\" hdrgm:HDRCapacityMax=\"\(log2Boost)\" "
                        + "hdrgm:BaseRenditionIsHDR=\"False\"/>")
            ])
        let directory = xmp(
            "<rdf:Description xmlns:Container=\"http://ns.google.com/photos/1.0/container/\" "
                + "xmlns:Item=\"http://ns.google.com/photos/1.0/container/item/\" "
                + "xmlns:hdrgm=\"http://ns.adobe.com/hdr-gain-map/1.0/\" hdrgm:Version=\"1.0\">"
                + "<Container:Directory><rdf:Seq>"
                + "<rdf:li rdf:parseType=\"Resource\"><Container:Item Item:Semantic=\"Primary\" "
                + "Item:Mime=\"image/jpeg\"/></rdf:li>"
                + "<rdf:li rdf:parseType=\"Resource\"><Container:Item Item:Semantic=\"GainMap\" "
                + "Item:Mime=\"image/jpeg\" Item:Length=\"\(gainMap.count)\"/></rdf:li>"
                + "</rdf:Seq></Container:Directory></rdf:Description>")
        let base = TestJPEG.encode(width: width, height: height, value: { _, _ in gray })

        // The MPF segment's size does not depend on its offsets, so lay the
        // primary image out once to learn where its TIFF header begins.
        let mpfSize = multiPicture(primarySize: 0, gainMapOffset: 0, gainMapSize: 0).count
        let primarySize = base.count + directory.count + mpfSize
        let tiffHeader = 2 + directory.count + 8
        let mpf = multiPicture(
            primarySize: primarySize, gainMapOffset: primarySize - tiffHeader,
            gainMapSize: gainMap.count)
        return Array(base[0..<2]) + directory + mpf + Array(base[2...]) + gainMap
    }

    private static func xmp(_ description: String) -> [UInt8] {
        let packet =
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF "
            + "xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">" + description
            + "</rdf:RDF></x:xmpmeta>"
        return TestJPEG.segment(
            0xE1, Array("http://ns.adobe.com/xap/1.0/\0".utf8) + Array(packet.utf8))
    }

    /// An APP2 Multi-Picture Format segment listing the primary image and the
    /// gain map, offsets counted from its big-endian TIFF header.
    private static func multiPicture(
        primarySize: Int, gainMapOffset: Int, gainMapSize: Int
    ) -> [UInt8] {
        let entries =
            be32(0x03_0000) + be32(primarySize) + be32(0) + be16(0) + be16(0)
            + be32(0) + be32(gainMapSize) + be32(gainMapOffset) + be16(0) + be16(0)
        var tiff: [UInt8] = Array("MM".utf8) + [0, 0x2A] + be32(8) + be16(3)
        tiff += be16(0xB000) + be16(7) + be32(4) + Array("0100".utf8)
        tiff += be16(0xB001) + be16(4) + be32(1) + be32(2)
        tiff += be16(0xB002) + be16(7) + be32(entries.count) + be32(8 + 2 + 3 * 12 + 4)
        tiff += be32(0)
        return TestJPEG.segment(0xE2, Array("MPF\0".utf8) + tiff + entries)
    }
}

private func be16(_ value: Int) -> [UInt8] {
    [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
}

private func be32(_ value: Int) -> [UInt8] {
    [
        UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF),
        UInt8(value & 0xFF),
    ]
}
