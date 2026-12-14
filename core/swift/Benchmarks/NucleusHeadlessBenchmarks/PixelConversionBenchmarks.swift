import NucleusBenchmarkSupport
import NucleusGraphics
import NucleusRenderModel

/// Raw pixel conversion as the image decoder runs it: the straight-alpha
/// layout notifications send, at each size class a sender uses, and at 1080p
/// one workload for each kind of work the conversion selects between.
@MainActor
func pixelConversionBenchmarks() -> [BenchmarkWorkload] {
    [
        pixelConversionWorkload(
            "icon", width: 48, height: 48, order: .rgba, isPremultiplied: false),
        pixelConversionWorkload(
            "medium", width: 512, height: 512, order: .rgba, isPremultiplied: false),
        pixelConversionWorkload(
            "1080p", width: 1_920, height: 1_080, order: .rgba, isPremultiplied: false),
        pixelConversionWorkload(
            "4k", width: 3_840, height: 2_160, order: .rgba, isPremultiplied: false),
        pixelConversionWorkload(
            "1080p", width: 1_920, height: 1_080, order: .rgba, isPremultiplied: true),
        pixelConversionWorkload(
            "1080p", width: 1_920, height: 1_080, order: .bgra, isPremultiplied: true),
        pixelConversionWorkload(
            "1080p", width: 1_920, height: 1_080, order: .argb, isPremultiplied: false),
        pixelConversionWorkload(
            "1080p", width: 1_920, height: 1_080, order: .rgb, isPremultiplied: false),
    ]
}

/// Each workload converts about one 4K image's worth of pixels, so a small
/// image's time is not lost in the clock's resolution.
private let pixelsPerWorkload = 3_840 * 2_160

@MainActor
private func pixelConversionWorkload(
    _ size: String, width: Int, height: Int, order: PixelChannelOrder, isPremultiplied: Bool
) -> BenchmarkWorkload {
    let seed: UInt64 = 0x5049_5845_4c43_4f4e
    let pixelCount = width * height
    let conversions = max(1, pixelsPerWorkload / pixelCount)
    let alpha = !order.hasAlpha ? "opaque" : isPremultiplied ? "premultiplied" : "straight"
    return BenchmarkWorkload(
        category: "render-model",
        name: "raw-pixel-conversion-\(size)-\(alpha)-\(order)",
        inputSize: UInt64(pixelCount),
        seed: seed,
        budgets: [
            .exact("pixels", UInt64(pixelCount)),
            .exact("conversions", UInt64(conversions)),
            .exact("copied_bytes", UInt64(conversions * pixelCount * 4)),
        ],
        body: {
            var state = seed
            var source = [UInt8](repeating: 0, count: pixelCount * order.sourceBytesPerPixel)
            for index in source.indices {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                source[index] = UInt8(truncatingIfNeeded: state >> 33)
            }
            let buffer = RawPixelBuffer(
                width: width, height: height, order: order, isPremultiplied: isPremultiplied,
                pixels: source)
            // The destination stands for the memory a decoder's image owns,
            // which the conversion does not allocate.
            var converted = [UInt8](repeating: 0, count: pixelCount * 4)
            var checksum = UInt64(pixelCount)
            var phases = BenchmarkPhaseRecorder()
            try phases.measure("conversion") {
                for _ in 0..<conversions {
                    var destination = converted.mutableSpan
                    guard buffer.writePremultipliedRGBA(into: &destination) else {
                        throw BenchmarkFailure.semantic("a well-formed buffer was rejected")
                    }
                    for index in stride(from: 0, to: converted.count, by: 4_099) {
                        checksum.mix(UInt64(converted[index]))
                    }
                }
            }
            return BenchmarkSample(
                metrics: [
                    "pixels": UInt64(pixelCount),
                    "conversions": UInt64(conversions),
                    "copied_bytes": UInt64(conversions * pixelCount * 4),
                ],
                semanticChecksum: checksum,
                phaseNanoseconds: phases.phaseNanoseconds)
        })
}
