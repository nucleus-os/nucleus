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

    /// Whether `fourcc` has an alpha channel. A format without one leaves
    /// those bits to its producer, which need not write them: an X server
    /// leaves them zero. They never reach a blend.
    package static func hasAlpha(_ fourcc: UInt32) -> Bool {
        switch fourcc {
        case xrgb8888, xbgr8888: false
        default: true
        }
    }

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
