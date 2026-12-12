package enum DrmFourcc {
    package static let xrgb8888: UInt32 = 0x3432_5258  // 'XR24'
    package static let argb8888: UInt32 = 0x3432_5241  // 'AR24'
    package static let xbgr8888: UInt32 = 0x3432_4258  // 'XB24'
    package static let abgr8888: UInt32 = 0x3432_4241  // 'AB24'
    package static let abgr16161616f: UInt32 = 0x4834_4241  // 'AB4H'
    package static let abgr2101010: UInt32 = 0x3033_4241  // 'AB30'

    /// The single-plane formats a client DMA-BUF may carry: the set the
    /// renderer probes for sampleable modifiers and the set buffer creation
    /// validates, so advertisement and acceptance share one table.
    package static let dmaBufFormats: [UInt32] = [
        xrgb8888, argb8888, xbgr8888, abgr8888, abgr16161616f, abgr2101010,
    ]

    /// The bytes one pixel of `fourcc` occupies, or nil for a format outside
    /// `dmaBufFormats`.
    package static func bytesPerPixel(_ fourcc: UInt32) -> UInt32? {
        switch fourcc {
        case xrgb8888, argb8888, xbgr8888, abgr8888, abgr2101010: 4
        case abgr16161616f: 8
        default: nil
        }
    }
}

/// Immutable backing. A storage provider keeps its lifetime charge until
/// the last pending, staged or scene reference is gone.
@MainActor
package protocol ClientShmStorage: AnyObject {
    func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T
}

/// Little-endian BGRA with premultiplied alpha, or BGRX with ignored X.
/// Row padding belongs to storage and is never part of the image.
@MainActor
package struct ClientShmImage {
    private enum Storage {
        case copied([UInt8])
        case retained(any ClientShmStorage)
    }
    private let storage: Storage
    package let width: Int32
    package let height: Int32
    package let stride: Int
    package let opaque: Bool
    let byteCount: Int

    private init?(width: Int, height: Int, stride: Int, drmFormat: UInt32, storage: Storage) {
        guard let w = Int32(exactly: width), let h = Int32(exactly: height),
            w > 0, h > 0, stride >= width * 4,
            drmFormat == DrmFourcc.xrgb8888 || drmFormat == DrmFourcc.argb8888
        else { return nil }
        let (size, overflow) = stride.multipliedReportingOverflow(by: height)
        guard !overflow else { return nil }
        self.width = w
        self.height = h
        self.stride = stride
        self.opaque = drmFormat == DrmFourcc.xrgb8888
        self.byteCount = size
        self.storage = storage
        guard withPixels({ $0.count == size }) else { return nil }
    }

    /// One tight copy made while the client mapping was borrowed.
    package init?(width: Int, height: Int, drmFormat: UInt32, copiedRows: [UInt8]) {
        guard Int32(exactly: width) != nil else { return nil }
        self.init(
            width: width, height: height, stride: width * 4, drmFormat: drmFormat,
            storage: .copied(copiedRows))
    }

    package init?(
        width: Int, height: Int, stride: Int, drmFormat: UInt32,
        retaining owner: any ClientShmStorage
    ) {
        self.init(
            width: width, height: height, stride: stride, drmFormat: drmFormat,
            storage: .retained(owner))
    }

    var copiedBytes: Int {
        if case .copied = storage { return byteCount }
        return 0
    }

    package func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T {
        switch storage {
        case .copied(let pixels): body(pixels.span)
        case .retained(let owner): owner.withPixels(body)
        }
    }
}
