package enum DrmFourcc {
    package static let xrgb8888: UInt32 = 0x3432_5258  // 'XR24'
    package static let argb8888: UInt32 = 0x3432_5241  // 'AR24'
    package static let xbgr8888: UInt32 = 0x3432_4258  // 'XB24'
    package static let abgr8888: UInt32 = 0x3432_4241  // 'AB24'
    package static let abgr16161616f: UInt32 = 0x4834_4241  // 'AB4H'
    package static let abgr2101010: UInt32 = 0x3033_4241  // 'AB30'
    /// 8-bit 4:2:0 YCbCr: a Y' plane, then a plane of Cb and Cr pairs.
    package static let nv12: UInt32 = 0x3231_564E  // 'NV12'
    /// `nv12` with 10 bits at the top of each 16.
    package static let p010: UInt32 = 0x3031_3050  // 'P010'

    package static let rgbFormats: [UInt32] = [
        xrgb8888, argb8888, xbgr8888, abgr8888, abgr16161616f, abgr2101010,
    ]
    package static let ycbcrFormats: [UInt32] = [nv12, p010]

    /// The formats a client DMA-BUF may carry: the set the renderer probes
    /// for sampleable modifiers and the set buffer creation validates, so
    /// advertisement and acceptance share one table.
    package static let dmaBufFormats = rgbFormats + ycbcrFormats

    package static func isYCbCr(_ fourcc: UInt32) -> Bool { ycbcrFormats.contains(fourcc) }

    /// Whether `fourcc` has an alpha channel. A format without one leaves
    /// those bits to its producer, which need not write them: an X server
    /// leaves them zero. They never reach a blend.
    package static func hasAlpha(_ fourcc: UInt32) -> Bool {
        switch fourcc {
        case xrgb8888, xbgr8888, nv12, p010: false
        default: true
        }
    }

    /// The planes `fourcc` stores an image in, in their order; empty for a
    /// format outside `dmaBufFormats`.
    package static func planes(_ fourcc: UInt32) -> [DrmPlaneFormat] {
        switch fourcc {
        case xrgb8888, argb8888, xbgr8888, abgr8888, abgr2101010:
            [DrmPlaneFormat(bytesPerSample: 4)]
        case abgr16161616f: [DrmPlaneFormat(bytesPerSample: 8)]
        case nv12:
            [DrmPlaneFormat(bytesPerSample: 1), DrmPlaneFormat(bytesPerSample: 2, subsampling: 2)]
        case p010:
            [DrmPlaneFormat(bytesPerSample: 2), DrmPlaneFormat(bytesPerSample: 4, subsampling: 2)]
        default: []
        }
    }
}

/// How one plane of a format stores its samples.
package struct DrmPlaneFormat: Equatable, Sendable {
    /// The bytes of one sample of every component the plane holds.
    package let bytesPerSample: UInt32
    /// The image's pixels per sample, across and down.
    package let subsampling: UInt32

    package init(bytesPerSample: UInt32, subsampling: UInt32 = 1) {
        self.bytesPerSample = bytesPerSample
        self.subsampling = subsampling
    }

    /// The bytes a row of an image `width` pixels wide holds. An odd width's
    /// last pixel has a chroma sample of its own.
    package func rowBytes(width: UInt32) -> UInt64 {
        samples(width) * UInt64(bytesPerSample)
    }

    /// The rows an image `height` pixels high holds.
    package func rows(height: UInt32) -> UInt64 { samples(height) }

    private func samples(_ pixels: UInt32) -> UInt64 {
        (UInt64(pixels) + UInt64(subsampling) - 1) / UInt64(subsampling)
    }
}
