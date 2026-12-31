#if os(Android)
import Android
#elseif os(Linux)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import CRT
#elseif arch(wasm32)
import WasmLibc
#endif

/// A tileable blue-noise threshold map: `size`² ranks spread so that every
/// threshold's pixels are as far apart as they can be, which is what makes
/// dithering with it invisible as a pattern. Made once, by Ulichney's
/// void-and-cluster method with a Gaussian filter, from a fixed seed.
enum BlueNoise {
    static let size = 64

    /// Each pixel's rank in `0..<size²`, rows top to bottom.
    static let ranks: [UInt16] = generate()

    /// The ranks as thresholds, for a texture of one channel: rank `k` is
    /// `(k + 0.5) / size²` of the range.
    static var thresholds: [Float] {
        let count = Float(size * size)
        return ranks.map { (Float($0) + 0.5) / count }
    }

    private static func generate() -> [UInt16] {
        let count = size * size
        let sigma = 1.5
        // The filter, toroidally wrapped, indexed by offset.
        var kernel = [Double](repeating: 0, count: count)
        for dy in 0..<size {
            for dx in 0..<size {
                let x = Double(min(dx, size - dx))
                let y = Double(min(dy, size - dy))
                kernel[dy * size + dx] = exp(-(x * x + y * y) / (2 * sigma * sigma))
            }
        }
        var energy = [Double](repeating: 0, count: count)
        func spread(_ pixel: Int, _ sign: Double) {
            let (px, py) = (pixel % size, pixel / size)
            for y in 0..<size {
                let dy = (y - py + size) % size
                for x in 0..<size {
                    let dx = (x - px + size) % size
                    energy[y * size + x] += sign * kernel[dy * size + dx]
                }
            }
        }
        func extreme(_ pattern: [Bool], ones: Bool, largest: Bool) -> Int {
            var best = -1
            for index in 0..<count where pattern[index] == ones {
                if best < 0
                    || (largest ? energy[index] > energy[best] : energy[index] < energy[best])
                {
                    best = index
                }
            }
            return best
        }

        // A random initial pattern of a tenth of the pixels, from a fixed seed.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var pattern = [Bool](repeating: false, count: count)
        var placed = 0
        while placed < count / 10 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let index = Int((state >> 33) % UInt64(count))
            if !pattern[index] {
                pattern[index] = true
                placed += 1
                spread(index, 1)
            }
        }
        // Move the tightest cluster into the largest void until it settles.
        while true {
            let cluster = extreme(pattern, ones: true, largest: true)
            pattern[cluster] = false
            spread(cluster, -1)
            let void = extreme(pattern, ones: false, largest: false)
            pattern[void] = true
            spread(void, 1)
            if void == cluster { break }
        }

        var ranks = [UInt16](repeating: 0, count: count)
        let initial = pattern
        let initialEnergy = energy
        // Rank the initial ones by removing tightest clusters.
        var rank = placed - 1
        while rank >= 0 {
            let cluster = extreme(pattern, ones: true, largest: true)
            pattern[cluster] = false
            spread(cluster, -1)
            ranks[cluster] = UInt16(rank)
            rank -= 1
        }
        // Fill the largest voids up to half, then the zeros' tightest
        // clusters, which are the voids once zeros are the minority.
        pattern = initial
        energy = initialEnergy
        rank = placed
        while rank < count / 2 {
            let void = extreme(pattern, ones: false, largest: false)
            pattern[void] = true
            spread(void, 1)
            ranks[void] = UInt16(rank)
            rank += 1
        }
        // Energy of the zeros: the filter over the complement.
        energy = [Double](repeating: 0, count: count)
        for index in 0..<count where !pattern[index] { spread(index, 1) }
        while rank < count {
            let cluster = extreme(pattern, ones: false, largest: true)
            pattern[cluster] = true
            spread(cluster, -1)
            ranks[cluster] = UInt16(rank)
            rank += 1
        }
        return ranks
    }
}
