// Pixel-layout vocabulary for the image seam.
//
// It lives beside the protocols rather than in the render tier because both
// sides of the seam speak it: a caller describes the layout it has, and the
// renderer normalizes it. Putting it in the render tier would force every
// producer to depend on the renderer to name a byte order.

/// The channel orders a raw pixel buffer can arrive in.
///
/// Notifications carry pixels over D-Bus rather than a path, and the sender
/// chooses the layout — so this is not a menu of conveniences, it is the set
/// that actually shows up.
public enum PixelChannelOrder: UInt8, Sendable, Equatable, CaseIterable {
    case rgba
    case bgra
    case argb
    case rgb
    case bgr

    /// Bytes per pixel in the *source* layout.
    public var sourceBytesPerPixel: Int {
        switch self {
        case .rgba, .bgra, .argb: 4
        case .rgb, .bgr: 3
        }
    }

    public var hasAlpha: Bool {
        switch self {
        case .rgba, .bgra, .argb: true
        case .rgb, .bgr: false
        }
    }
}

/// Byte layout of an image borrowed from a storage lease. The last row
/// may omit trailing padding unless a transfer reads the entire stride.
package struct PixelStorageLayout: Equatable, Sendable {
    package let bytes: Range<Int>

    package init?(
        width: Int, height: Int, stride: Int, order: PixelChannelOrder,
        offset: Int = 0, alignment: Int = 1, capacity: Int, paddedLastRow: Bool = false
    ) {
        guard width > 0, height > 0, offset >= 0, offset <= capacity,
            alignment > 0, alignment.nonzeroBitCount == 1,
            offset.isMultiple(of: alignment), stride.isMultiple(of: alignment)
        else { return nil }
        let (packed, overflow) = width.multipliedReportingOverflow(by: order.sourceBytesPerPixel)
        guard !overflow, stride >= packed else { return nil }
        let last = paddedLastRow ? stride : packed
        let available = capacity - offset
        guard last <= available, height - 1 <= (available - last) / stride else { return nil }
        bytes = offset..<(offset + (height - 1) * stride + last)
    }
}

/// Channel and alpha interpretation of a four-byte client transfer.
package enum ClientPixelFormat: Sendable {
    case premultipliedBGRA
    case opaqueBGRX
}
