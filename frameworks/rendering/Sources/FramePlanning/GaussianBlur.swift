package import RenderModel

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import CRT
#elseif arch(wasm32)
import WasmLibc
#endif

/// A Gaussian blur whose deviation an application chose, in the output's
/// pixels.
///
/// Up to a deviation of four, one pass along each axis takes it. A wider one is
/// taken from a source halved until it is that narrow, and brought back in one
/// step. Halving and enlarging spread the source by a known variance, and the
/// two passes make up what is left, so the variances add up to the one chosen.
///
/// Each size is a grid that begins where the output does. What a pixel comes
/// out as follows from its place on that grid alone, so drawing a part gives
/// the pixels that drawing everything would.
package struct GaussianBlur: Hashable, Sendable {
    package let sigma: Double

    /// The widest that is taken without another halving.
    private static let widest = 4.0
    /// How many deviations from a pixel still matter to it.
    private static let reach = 3.5

    /// Nil for a deviation that changes nothing.
    package init?(sigma: Double) {
        guard sigma.isFinite, sigma > 0.03 else { return nil }
        self.sigma = sigma
    }

    /// How often the source is halved.
    package var levels: Int {
        var (levels, sigma) = (0, sigma)
        while sigma > Self.widest {
            sigma /= 2
            levels += 1
        }
        return levels
    }

    /// The deviation left to the two passes, in pixels of the smallest size.
    ///
    /// Halving weights the four nearest pixels along an axis by 1, 3, 3 and 1,
    /// which has a variance of 3/4 of a pixel. Over all of them that comes to
    /// `(4^levels - 1) / 4` of the source's. Enlarging by a cubic B-spline has
    /// one of 1/3 of the smallest size's.
    package var remainder: Double {
        let levels = levels
        if levels == 0 { return sigma }
        let area = Double(1 << (2 * levels))
        return (sigma * sigma / area - (1 - 1 / area) / 4 - 1.0 / 3).squareRoot()
    }

    /// How many pixels to each side of its own a pixel of the two passes takes.
    package var radius: Int32 { Int32((Self.reach * remainder).rounded(.up)) }

    /// What a pixel of the two passes samples through a linear filter: itself,
    /// weighted by `center`, and up to seven `pairs` of the pixels to both
    /// sides. Each has how far away it lies, between two pixels that it blends
    /// as the Gaussian does, and the weight of them both. All the weights add
    /// up to one.
    package var samples: (center: Float, pairs: [SIMD2<Float>]) {
        let variance = remainder * remainder
        let weights = (0...Int(radius)).map { exp(-Double($0 * $0) / (2 * variance)) }
        let total = 2 * weights.reduce(0, +) - weights[0]
        let pairs = stride(from: 1, to: weights.count, by: 2).compactMap { near in
            let far = near + 1 < weights.count ? weights[near + 1] : 0
            let both = weights[near] + far
            // One too light to matter ends them.
            return both / total < 1e-9
                ? nil : SIMD2(Float(Double(near) + far / both), Float(both / total))
        }
        return (Float(weights[0] / total), pairs)
    }

    /// One pass, from an image into the next.
    package struct Step: Equatable, Sendable {
        package enum Kind: Equatable, Sendable {
            case halve, alongRows, alongColumns
        }

        package let kind: Kind
        /// How often the source was halved to get what it draws.
        package let level: Int
        /// All it samples, and what it draws, each on the grid of its size.
        /// Past what it samples the outermost pixels go on.
        package let reads: RegionRect
        package let writes: RegionRect
    }

    /// The steps that `area` of the result takes, in order. The result samples
    /// all that the last one draws.
    package func steps(drawing area: RegionRect, of output: RegionRect) -> [Step] {
        precondition(
            !area.isEmpty && area.intersection(output) == area, "a part outside of the source")
        precondition(output.x == 0 && output.y == 0, "an output that begins elsewhere")
        let levels = levels
        let radius = radius
        let sources = sources(of: output, levels: levels)
        let source = sources[levels]
        // Back from what is drawn to what that takes.
        let blurred = sampled(for: area)
        let columns = RegionRect(
            x: blurred.x, y: blurred.y - radius, width: blurred.width,
            height: blurred.height + 2 * radius)
        // Rows past the source's are like its outermost, and so is what the
        // first pass makes of them.
        let rows = Self.clamped(columns, to: source, along: .alongColumns)
        let row = RegionRect(
            x: rows.x - radius, y: rows.y, width: rows.width + 2 * radius, height: rows.height)
        var wanted = Self.clamped(row, to: source, along: .alongRows)
        var steps = [
            Step(kind: .alongColumns, level: levels, reads: rows, writes: blurred),
            Step(kind: .alongRows, level: levels, reads: wanted, writes: rows),
        ]
        for level in (0..<levels).reversed() {
            let four = RegionRect(
                x: 2 * wanted.x - 1, y: 2 * wanted.y - 1, width: 2 * wanted.width + 2,
                height: 2 * wanted.height + 2)
            let reads = Self.clamped(
                Self.clamped(four, to: sources[level], along: .alongRows), to: sources[level],
                along: .alongColumns)
            steps.append(Step(kind: .halve, level: level + 1, reads: reads, writes: wanted))
            wanted = reads
        }
        return steps.reversed()
    }

    /// The pixels of the source that show in `area` of the result.
    package func reads(for area: RegionRect, of output: RegionRect) -> RegionRect {
        steps(drawing: area, of: output)[0].reads
    }

    /// The pixels of the blurred smallest size that `area` of the result
    /// samples: the four nearest along each axis, or its own if nothing was
    /// halved.
    private func sampled(for area: RegionRect) -> RegionRect {
        let levels = levels
        if levels == 0 { return area }
        let ratio = Double(1 << levels)
        func axis(_ start: Int32, _ length: Int32) -> (start: Int32, length: Int32) {
            /// The last pixel whose center lies at or before one of the result.
            func before(_ pixel: Int32) -> Int32 {
                Int32(((Double(pixel) + 0.5) / ratio - 0.5).rounded(.down))
            }
            let first = before(start) - 1
            return (first, before(start + length - 1) + 3 - first)
        }
        let x = axis(area.x, area.width)
        let y = axis(area.y, area.height)
        return RegionRect(x: x.start, y: y.start, width: x.length, height: y.length)
    }

    /// The pixels of each size, the source's own first, past which all are like
    /// the outermost. Halving a source whose outermost pixels go on leaves a
    /// pixel or two outside of it that still differ.
    private func sources(of output: RegionRect, levels: Int) -> [RegionRect] {
        func half(_ first: Int32, _ last: Int32) -> (first: Int32, last: Int32) {
            ((first >> 1) - 1, (last >> 1) + 1)
        }
        var sources = [output]
        for level in 0..<levels {
            let larger = sources[level]
            let x = half(larger.x, larger.x + larger.width - 1)
            let y = half(larger.y, larger.y + larger.height - 1)
            sources.append(
                RegionRect(
                    x: x.first, y: y.first, width: x.last - x.first + 1,
                    height: y.last - y.first + 1))
        }
        return sources
    }

    /// The pixels of `source` that stand for `area` along one axis.
    private static func clamped(
        _ area: RegionRect, to source: RegionRect, along kind: Step.Kind
    ) -> RegionRect {
        func axis(
            _ start: Int32, _ length: Int32, _ first: Int32, _ count: Int32
        ) -> (start: Int32, length: Int32) {
            let last = first + count - 1
            let from = min(max(start, first), last)
            return (from, min(max(start + length - 1, first), last) - from + 1)
        }
        var (x, y) = ((start: area.x, length: area.width), (start: area.y, length: area.height))
        if kind == .alongRows {
            x = axis(area.x, area.width, source.x, source.width)
        } else {
            y = axis(area.y, area.height, source.y, source.height)
        }
        return RegionRect(x: x.start, y: y.start, width: x.length, height: y.length)
    }
}
