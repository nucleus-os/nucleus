package import NucleusGraphics

/// A raw image as it arrives from a sender: pixels, a layout, and a stride.
///
/// Stride is separate from width because a sender is free to pad rows, and
/// assuming `width * bytesPerPixel` silently skews every row after the first
/// into a diagonal smear.
package struct RawPixelBuffer: Equatable, Sendable {
    package var width: Int
    package var height: Int
    /// Bytes per row in `pixels`, which may exceed `width * bytesPerPixel`.
    package var rowStride: Int
    package var order: PixelChannelOrder
    /// Whether the source's colour channels are already multiplied by alpha.
    ///
    /// The D-Bus notification spec says they are not, and the GPU wants them to
    /// be, so this defaults to the D-Bus contract rather than the GPU's.
    package var isPremultiplied: Bool
    package var pixels: [UInt8]

    package init(
        width: Int, height: Int, rowStride: Int? = nil,
        order: PixelChannelOrder, isPremultiplied: Bool = false, pixels: [UInt8]
    ) {
        self.width = width
        self.height = height
        if let rowStride {
            self.rowStride = rowStride
        } else {
            let packed = width.multipliedReportingOverflow(
                by: order.sourceBytesPerPixel)
            // Zero is always rejected below. Preserve construction as a total
            // operation even for adversarial dimensions so validation, hashing,
            // and diagnostics can inspect malformed sender input without trapping.
            self.rowStride = packed.overflow ? 0 : packed.partialValue
        }
        self.order = order
        self.isPremultiplied = isPremultiplied
        self.pixels = pixels
    }

    /// Whether the buffer holds enough bytes for the geometry it claims.
    ///
    /// The last row needs only its pixels, not a full stride — senders routinely
    /// omit the final padding, and rejecting those would reject valid buffers.
    package var isWellFormed: Bool {
        PixelStorageLayout(
            width: width, height: height, stride: rowStride, order: order, capacity: pixels.count)
            != nil
    }

    /// Write the image as tightly packed premultiplied RGBA8888, which is what
    /// the texture upload path takes, into `destination`: exactly
    /// `width * height * 4` bytes. Returns `false`, having written nothing, if
    /// the buffer does not describe itself consistently or `destination` is
    /// another size.
    ///
    /// The caller supplies the destination so a decoder can pass the memory its
    /// image will own: the conversion is then the only pass over the pixels,
    /// and no second copy of them exists.
    ///
    /// A straight colour channel becomes `(channel * alpha + 127) / 255`.
    /// Rounding rather than truncating: truncating loses roughly half a level
    /// on every channel of every pixel, which reads as a uniform darkening
    /// across any semi-transparent image.
    package func writePremultipliedRGBA(into destination: inout MutableSpan<UInt8>) -> Bool {
        guard isWellFormed else { return false }
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow else { return false }
        let (byteCount, countOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !countOverflow, destination.count == byteCount else { return false }

        // Unchecked from here. `isWellFormed` proved that row `y` holds
        // `width` source pixels at `y * rowStride`, and the count above that
        // it holds `width` destination pixels at `y * rowBytes`; every access
        // below stays inside one such row.
        pixels.withUnsafeBytes { source in
            destination.withUnsafeMutableBytes { output in
                guard let from = source.baseAddress, let to = output.baseAddress else { return }
                for y in 0..<height {
                    let sourceRow = unsafe from + y * rowStride
                    let outputRow = unsafe to + y * rowBytes
                    switch (order, isPremultiplied) {
                    case (.rgba, true):
                        unsafe outputRow.copyMemory(from: sourceRow, byteCount: rowBytes)
                    case (.rgba, false):
                        unsafe Self.convertWords(sourceRow, outputRow, width) {
                            Self.premultiplied($0)
                        }
                    case (.bgra, true):
                        unsafe Self.convertWords(sourceRow, outputRow, width) {
                            Self.exchangingRedAndBlue($0)
                        }
                    case (.bgra, false):
                        unsafe Self.convertWords(sourceRow, outputRow, width) {
                            Self.premultiplied(Self.exchangingRedAndBlue($0))
                        }
                    case (.argb, true):
                        unsafe Self.convertWords(sourceRow, outputRow, width) {
                            Self.movingAlphaLast($0)
                        }
                    case (.argb, false):
                        unsafe Self.convertWords(sourceRow, outputRow, width) {
                            Self.premultiplied(Self.movingAlphaLast($0))
                        }
                    case (.rgb, _):
                        unsafe Self.expandOpaque(sourceRow, outputRow, width, red: 0, blue: 2)
                    case (.bgr, _):
                        unsafe Self.expandOpaque(sourceRow, outputRow, width, red: 2, blue: 0)
                    }
                }
            }
        }
        return true
    }

    // The conversions below treat a four-byte pixel as one little-endian word:
    // its first byte is the word's low eight bits. An RGBA pixel is therefore
    // red in bits 0-7, green in 8-15, blue in 16-23 and alpha in 24-31. One
    // word a pixel, with no branch on its value, is the form the optimizer
    // turns into vector code on every target.

    /// Convert `count` four-byte pixels from `source` into `output`.
    @inline(__always)
    private static func convertWords(
        _ source: UnsafeRawPointer, _ output: UnsafeMutableRawPointer, _ count: Int,
        _ convert: (UInt32) -> UInt32
    ) {
        for x in 0..<count {
            let pixel = UInt32(
                littleEndian: unsafe source.loadUnaligned(fromByteOffset: x &* 4, as: UInt32.self))
            unsafe output.storeBytes(
                of: convert(pixel).littleEndian, toByteOffset: x &* 4, as: UInt32.self)
        }
    }

    /// Convert `count` three-byte pixels, whose red and blue channels are the
    /// bytes at those offsets, into opaque RGBA.
    @inline(__always)
    private static func expandOpaque(
        _ source: UnsafeRawPointer, _ output: UnsafeMutableRawPointer, _ count: Int,
        red: Int, blue: Int
    ) {
        for x in 0..<count {
            let r = UInt32(unsafe source.load(fromByteOffset: x &* 3 &+ red, as: UInt8.self))
            let g = UInt32(unsafe source.load(fromByteOffset: x &* 3 &+ 1, as: UInt8.self))
            let b = UInt32(unsafe source.load(fromByteOffset: x &* 3 &+ blue, as: UInt8.self))
            let pixel = r | (g << 8) | (b << 16) | 0xFF00_0000
            unsafe output.storeBytes(
                of: pixel.littleEndian, toByteOffset: x &* 4, as: UInt32.self)
        }
    }

    /// BGRA as RGBA, or the reverse.
    @inline(__always)
    private static func exchangingRedAndBlue(_ pixel: UInt32) -> UInt32 {
        (pixel & 0xFF00_FF00) | ((pixel & 0x00FF_0000) >> 16) | ((pixel & 0x0000_00FF) << 16)
    }

    /// ARGB as RGBA.
    @inline(__always)
    private static func movingAlphaLast(_ pixel: UInt32) -> UInt32 {
        (pixel >> 8) | (pixel << 24)
    }

    /// A straight RGBA pixel with its colour channels multiplied by its alpha.
    ///
    /// With `t = channel * alpha + 128`, `(t + (t >> 8)) >> 8` equals
    /// `(channel * alpha + 127) / 255` for every pair of bytes, without a
    /// division. `t` and the sum both fit sixteen bits, so red and blue are
    /// computed together in the two halves of one word.
    @inline(__always)
    private static func premultiplied(_ pixel: UInt32) -> UInt32 {
        let alpha = pixel >> 24
        var redBlue = (pixel & 0x00FF_00FF) &* alpha &+ 0x0080_0080
        redBlue = ((redBlue &+ ((redBlue >> 8) & 0x00FF_00FF)) >> 8) & 0x00FF_00FF
        var green = ((pixel >> 8) & 0xFF) &* alpha &+ 0x80
        green = (green &+ (green >> 8)) & 0xFF00
        return redBlue | green | (alpha << 24)
    }

    /// A content hash, for deduplicating registrations of identical pixels.
    ///
    /// Raw buffers have no path to key on, and a notification that re-sends the
    /// same icon on every update would otherwise register a new decode each
    /// time. FNV-1a over the geometry and the bytes.
    package func contentHash() -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ byte: UInt8) {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        for value in [width, height, rowStride] {
            let word = UInt64(truncatingIfNeeded: value)
            for shift in stride(from: 0, to: UInt64.bitWidth, by: UInt8.bitWidth) {
                mix(UInt8(truncatingIfNeeded: word >> UInt64(shift)))
            }
        }
        mix(order.rawValue)
        mix(isPremultiplied ? 1 : 0)
        for byte in pixels { mix(byte) }
        return hash
    }
}
