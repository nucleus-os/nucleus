/// What an encoded image's header says, read without decoding any pixels.
///
/// The renderer decodes; this side of the seam only needs to know whether a
/// resource is an image the renderer can draw, and how large it is, so a view
/// can lay out against its aspect ratio and report its size before the decode
/// happens.
enum EncodedImageHeader: Equatable {
    /// A raster image of the given pixel dimensions.
    case raster(width: Int, height: Int)
    /// A vector document, which takes the size it is drawn at.
    case vector
    /// More bytes are needed to find the dimensions.
    case incomplete
    /// Not an image format the renderer decodes.
    case unrecognized

    /// The header of the encoded image whose leading bytes are `bytes`.
    static func read(_ bytes: [UInt8]) -> EncodedImageHeader {
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            guard bytes.count >= 24 else { return .incomplete }
            return raster(bigEndian32(bytes, 16), bigEndian32(bytes, 20))
        }
        if bytes.starts(with: [0xFF, 0xD8]) {
            return jpeg(bytes)
        }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) {
            guard bytes.count >= 10 else { return .incomplete }
            return raster(littleEndian16(bytes, 6), littleEndian16(bytes, 8))
        }
        if bytes.starts(with: Array("RIFF".utf8)) {
            guard bytes.count >= 12 else { return .incomplete }
            guard bytes[8..<12].elementsEqual("WEBP".utf8) else { return .unrecognized }
            return webp(bytes)
        }
        if bytes.starts(with: Array("BM".utf8)) {
            guard bytes.count >= 26 else { return .incomplete }
            let width = Int(Int32(bitPattern: UInt32(littleEndian32(bytes, 18))))
            let height = Int(Int32(bitPattern: UInt32(littleEndian32(bytes, 22))))
            // A negative height marks a top-down bitmap.
            return raster(abs(width), abs(height))
        }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0x00]) {
            // An icon file: the first entry's size, where 0 means 256.
            guard bytes.count >= 8 else { return .incomplete }
            return raster(
                bytes[6] == 0 ? 256 : Int(bytes[6]), bytes[7] == 0 ? 256 : Int(bytes[7]))
        }
        if looksLikeSVG(bytes) { return .vector }
        return bytes.count < 16 ? .incomplete : .unrecognized
    }

    private static func raster(_ width: Int, _ height: Int) -> EncodedImageHeader {
        width > 0 && height > 0 ? .raster(width: width, height: height) : .unrecognized
    }

    /// Walks the JPEG markers to the first start-of-frame, which states the
    /// frame's dimensions.
    private static func jpeg(_ bytes: [UInt8]) -> EncodedImageHeader {
        var offset = 2
        while true {
            // Markers may be preceded by any number of fill bytes.
            while offset < bytes.count, bytes[offset] == 0xFF,
                offset + 1 < bytes.count, bytes[offset + 1] == 0xFF
            {
                offset += 1
            }
            guard offset + 4 <= bytes.count else { return .incomplete }
            guard bytes[offset] == 0xFF else { return .unrecognized }
            let marker = bytes[offset + 1]
            // Markers without a length: TEM and the restart markers.
            if marker == 0x01 || (0xD0...0xD7).contains(marker) {
                offset += 2
                continue
            }
            if marker == 0xD9 || marker == 0xDA { return .unrecognized }
            let length = bigEndian16(bytes, offset + 2)
            guard length >= 2 else { return .unrecognized }
            let isStartOfFrame =
                (0xC0...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8
                && marker != 0xCC
            if isStartOfFrame {
                guard offset + 9 <= bytes.count else { return .incomplete }
                return raster(bigEndian16(bytes, offset + 7), bigEndian16(bytes, offset + 5))
            }
            offset += 2 + length
        }
    }

    private static func webp(_ bytes: [UInt8]) -> EncodedImageHeader {
        guard bytes.count >= 30 else { return .incomplete }
        let chunk = String(decoding: bytes[12..<16], as: UTF8.self)
        switch chunk {
        case "VP8 ":
            // The frame tag, then the start code, then 14-bit dimensions.
            guard bytes[23..<26].elementsEqual([0x9D, 0x01, 0x2A]) else { return .unrecognized }
            return raster(littleEndian16(bytes, 26) & 0x3FFF, littleEndian16(bytes, 28) & 0x3FFF)
        case "VP8L":
            guard bytes[20] == 0x2F else { return .unrecognized }
            let bits = littleEndian32(bytes, 21)
            return raster((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1)
        case "VP8X":
            let width = Int(bytes[24]) | Int(bytes[25]) << 8 | Int(bytes[26]) << 16
            let height = Int(bytes[27]) | Int(bytes[28]) << 8 | Int(bytes[29]) << 16
            return raster(width + 1, height + 1)
        default:
            return .unrecognized
        }
    }

    /// SVG is recognized by content, as the renderer recognizes it: a `<svg`
    /// root within the first 256 bytes, after any declaration or comment.
    private static func looksLikeSVG(_ bytes: [UInt8]) -> Bool {
        let window = bytes.prefix(256)
        guard window.count >= 4 else { return false }
        let lower = window.map { $0 | 0x20 }
        for index in lower.indices.dropLast(3)
        where window[index] == UInt8(ascii: "<") && lower[index + 1] == UInt8(ascii: "s")
            && lower[index + 2] == UInt8(ascii: "v") && lower[index + 3] == UInt8(ascii: "g")
        {
            return true
        }
        return false
    }

    private static func bigEndian16(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }

    private static func bigEndian32(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8
            | Int(bytes[offset + 3])
    }

    private static func littleEndian16(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
    }

    private static func littleEndian32(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16
            | Int(bytes[offset + 3]) << 24
    }
}
