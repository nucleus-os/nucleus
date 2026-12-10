// Client SHM buffers name their pixel layout with DRM fourcc codes on every
// platform. Conversion to RGBA happens on the CPU before any GPU upload, so it
// belongs to the backend-neutral core.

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

struct ClientShmConversionMetrics: Equatable, Sendable {
    var fullSizeOwnedAllocations: UInt64
    var ownedAllocationBytes: UInt64
    var bytesCopied: UInt64
}

struct ClientShmConversion: Equatable, Sendable {
    var pixels: [UInt8]
    var metrics: ClientShmConversionMetrics
}

/// Convert a committed wl_shm client buffer into the RGBA byte layout consumed
/// by `makeRasterImageRGBA`. wl_shm's ARGB8888/XRGB8888 values map to DRM
/// AR24/XR24, whose little-endian memory order is BGRA/BGRX.
package func convertClientShmToRGBA(
    pixels: Span<UInt8>,
    width: UInt32,
    height: UInt32,
    drmFormat: UInt32,
    stride: UInt32
) -> [UInt8]? {
    convertClientShmToRGBAWithMetrics(
        pixels: pixels,
        width: width,
        height: height,
        drmFormat: drmFormat,
        stride: stride
    )?.pixels
}

func convertClientShmToRGBAWithMetrics(
    pixels: Span<UInt8>,
    width: UInt32,
    height: UInt32,
    drmFormat: UInt32,
    stride: UInt32
) -> ClientShmConversion? {
    guard width > 0, height > 0 else { return nil }

    let (minimumStride, minimumStrideOverflow) =
        UInt64(width).multipliedReportingOverflow(by: 4)
    guard !minimumStrideOverflow, UInt64(stride) >= minimumStride else { return nil }

    let (sourceByteCount, sourceByteCountOverflow) =
        UInt64(stride).multipliedReportingOverflow(by: UInt64(height))
    let (pixelCount, pixelCountOverflow) =
        UInt64(width).multipliedReportingOverflow(by: UInt64(height))
    let (destinationByteCount, destinationByteCountOverflow) =
        pixelCount.multipliedReportingOverflow(by: 4)
    guard
        !sourceByteCountOverflow,
        !pixelCountOverflow,
        !destinationByteCountOverflow,
        let sourceCount = Int(exactly: sourceByteCount),
        let destinationCount = Int(exactly: destinationByteCount),
        let rowStride = Int(exactly: stride),
        let destinationRowBytes = Int(exactly: minimumStride),
        pixels.count >= sourceCount
    else { return nil }

    let opaque: Bool
    switch drmFormat {
    case DrmFourcc.argb8888:
        opaque = false
    case DrmFourcc.xrgb8888:
        opaque = true
    default:
        return nil
    }

    let converted = unsafe [UInt8](unsafeUninitializedCapacity: destinationCount) {
        destination, initializedCount in
        guard let destinationBase = destination.baseAddress else {
            initializedCount = 0
            return
        }
        for y in 0..<Int(height) {
            let sourceRow = y * rowStride
            let destinationRow = unsafe destinationBase.advanced(by: y * destinationRowBytes)
            for x in 0..<Int(width) {
                let sourcePixel = sourceRow + x * 4
                let destinationPixel = unsafe destinationRow.advanced(by: x * 4)
                unsafe destinationPixel[0] = pixels[sourcePixel + 2]
                unsafe destinationPixel[1] = pixels[sourcePixel + 1]
                unsafe destinationPixel[2] = pixels[sourcePixel]
                unsafe destinationPixel[3] = opaque ? 255 : pixels[sourcePixel + 3]
            }
        }
        initializedCount = destinationCount
    }
    return ClientShmConversion(
        pixels: converted,
        metrics: ClientShmConversionMetrics(
            fullSizeOwnedAllocations: 1,
            ownedAllocationBytes: UInt64(destinationCount),
            bytesCopied: UInt64(destinationCount)))
}
