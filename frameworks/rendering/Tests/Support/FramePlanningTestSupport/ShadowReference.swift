package import FramePlanning
import Foundation

/// What shadows look like, worked out apart from any renderer.
///
/// A renderer takes a rectangle's blur and subtracts what the corners lose.
/// This follows the outline instead: thin rows of the shape, each blurred
/// exactly along both axes and averaged over the square of the pixel.
package enum ShadowReference {
    package struct Case: Sendable {
        package let name: String
        /// The opaque color beneath, which eight bits hold exactly.
        package let ground: SIMD3<Double>
        /// In the order they are drawn.
        package let shadows: [ShadowQuad]
        /// How far a pixel may be from `colors`, in steps of eight bits.
        package let tolerance: Double

        /// White over black shows the coverage itself. Half a step is its
        /// rounding, and the rest what the arithmetic may be off by.
        fileprivate init(
            _ name: String, _ shape: PlanRect, radii: (Float, Float, Float, Float),
            blurSigma: Float, scale: SIMD2<Float> = SIMD2(1, 1)
        ) {
            self.name = name
            ground = SIMD3()
            shadows = [
                ShadowQuad(
                    shape: shape, cornerRadii: radii, blurSigma: blurSigma, scale: scale,
                    color: (1, 1, 1, 1))
            ]
            tolerance = 0.75
        }

        /// Colors over a color. A device can round the color and the alpha of
        /// each shadow before it blends them, and then what comes out. That is
        /// up to a step and a half.
        fileprivate init(_ name: String, _ shadows: [ShadowQuad]) {
            self.name = name
            ground = SIMD3(224, 192, 160) / 255
            self.shadows = shadows
            tolerance = 1.75 * Double(shadows.count)
        }

        /// `ground` with the shadows over it: red, green and blue from 0 to
        /// 255, not rounded, row by row.
        package var colors: [SIMD3<Double>] {
            var colors = Array(repeating: ground, count: width * height)
            for shadow in shadows {
                let color = SIMD3(
                    Double(shadow.color.0), Double(shadow.color.1), Double(shadow.color.2))
                let alpha = Double(shadow.color.3 * shadow.alpha)
                for (pixel, covered) in coverage(of: shadow).enumerated() {
                    colors[pixel] += (color - colors[pixel]) * (alpha * covered)
                }
            }
            return colors.map { $0 * 255 }
        }
    }

    /// The pixels that `cases` are drawn into.
    package static let width = 96
    package static let height = 64

    package static let cases = [
        // Its middle, in the lower right, is one color.
        Case(
            "window", PlanRect(x: 20, y: 14, w: 700, h: 500), radii: (12, 12, 12, 12), blurSigma: 5),
        Case(
            "fractional", PlanRect(x: 18.25, y: 15.5, w: 57.375, h: 30.75),
            radii: (7.3, 7.3, 7.3, 7.3), blurSigma: 4.6),
        Case(
            "unequal corners", PlanRect(x: 16, y: 14, w: 64, h: 36), radii: (0, 4, 12, 18),
            blurSigma: 3),
        // The corners are given more room than there is.
        Case(
            "pill", PlanRect(x: 20, y: 20, w: 56, h: 24), radii: (50, 50, 50, 50), blurSigma: 4),
        Case(
            "wider blur than shape", PlanRect(x: 40, y: 28, w: 16, h: 8), radii: (3, 3, 3, 3),
            blurSigma: 9),
        Case(
            "tight blur", PlanRect(x: 10, y: 8, w: 76, h: 48), radii: (24, 24, 24, 24),
            blurSigma: 0.7),
        Case(
            "hairline", PlanRect(x: 14.3, y: 30.2, w: 68, h: 1.5), radii: (0.75, 0.75, 0.75, 0.75),
            blurSigma: 2),
        Case(
            "shrunk unevenly", PlanRect(x: 20, y: 16, w: 56, h: 32), radii: (14, 20, 14, 6),
            blurSigma: 6, scale: SIMD2(0.5, 0.75)),
        Case(
            "stretched", PlanRect(x: 24.5, y: 12.75, w: 50, h: 38), radii: (9, 9, 9, 9),
            blurSigma: 3, scale: SIMD2(2.2, 0.6)),
        Case(
            "past the edges", PlanRect(x: -30, y: -20, w: 80, h: 50), radii: (16, 16, 16, 16),
            blurSigma: 6),
        Case(
            "translucent",
            [
                ShadowQuad(
                    shape: PlanRect(x: 18.25, y: 15.5, w: 57.375, h: 30.75),
                    cornerRadii: (7.3, 7.3, 7.3, 7.3), blurSigma: 4.6, color: (0.1, 0.2, 0.7, 0.9),
                    alpha: 0.83)
            ]),
        Case(
            "overlapping",
            [
                ShadowQuad(
                    shape: PlanRect(x: 14, y: 12, w: 44, h: 30), cornerRadii: (8, 8, 8, 8),
                    blurSigma: 4, color: (0.8, 0.1, 0.2, 0.7)),
                ShadowQuad(
                    shape: PlanRect(x: 36, y: 20, w: 46, h: 30), cornerRadii: (10, 10, 10, 10),
                    blurSigma: 5, color: (0, 0.1, 0.6, 0.6), alpha: 0.8),
            ]),
    ]

    /// The share of each pixel that the blurred shape covers.
    private static func coverage(of shadow: ShadowQuad) -> [Double] {
        let scale = SIMD2(Double(shadow.scale.x), Double(shadow.scale.y))
        let sigma = Double(shadow.blurSigma) * scale
        var pixels = [Double](repeating: 0, count: width * height)
        for row in rows(of: shadow, scale: scale) {
            let across = (0..<width).map { below(row.x - Double($0), sigma.x) * row.sign }
            for y in 0..<height {
                let share =
                    below(row.end - Double(y), sigma.y) - below(row.start - Double(y), sigma.y)
                guard share > 1e-12 else { continue }
                for x in 0..<width { pixels[y * width + x] += share * across[x] }
            }
        }
        return pixels
    }

    /// Everything left of `x` between two heights. What the left side bounds
    /// is taken from what the right side does.
    private struct Row {
        var start: Double
        var end: Double
        var x: Double
        var sign: Double
    }

    private static func rows(of shadow: ShadowQuad, scale: SIMD2<Double>) -> [Row] {
        let shape = shadow.shape
        let (left, top) = (Double(shape.x), Double(shape.y))
        let (right, bottom) = (left + Double(shape.w), top + Double(shape.h))
        var radii = [
            shadow.cornerRadii.0, shadow.cornerRadii.1, shadow.cornerRadii.2, shadow.cornerRadii.3,
        ].map(Double.init)
        // Corners that do not fit shrink together.
        let room = [
            (radii[0] + radii[1]) * scale.x / (right - left),
            (radii[2] + radii[3]) * scale.x / (right - left),
            (radii[0] + radii[3]) * scale.y / (bottom - top),
            (radii[1] + radii[2]) * scale.y / (bottom - top),
        ].reduce(1, max)
        radii = radii.map { $0 / room }

        var rows: [Row] = []
        for (side, inward, sign, upper, lower) in [
            (left, 1.0, -1.0, radii[0], radii[3]), (right, -1.0, 1.0, radii[1], radii[2]),
        ] {
            // Thin enough that the largest corner here is no staircase to the
            // tightest blur.
            let steps = 256
            for (radius, edge, down) in [(upper, top, 1.0), (lower, bottom, -1.0)]
            where radius > 0 {
                func depth(_ step: Double) -> Double {
                    radius * scale.y * (1 - cos(step / Double(steps) * .pi / 2))
                }
                for step in 0..<steps {
                    let turn = (Double(step) + 0.5) / Double(steps) * .pi / 2
                    let ends = [depth(Double(step)), depth(Double(step + 1))].map {
                        edge + down * $0
                    }
                    rows.append(
                        Row(
                            start: min(ends[0], ends[1]), end: max(ends[0], ends[1]),
                            x: side + inward * radius * scale.x * (1 - sin(turn)), sign: sign))
                }
            }
            rows.append(
                Row(
                    start: top + upper * scale.y, end: bottom - lower * scale.y, x: side,
                    sign: sign))
        }
        return rows
    }

    /// The share of a Gaussian below `edge`, averaged over where its center
    /// lies between 0 and 1.
    private static func below(_ edge: Double, _ sigma: Double) -> Double {
        func integral(_ t: Double) -> Double {
            t * erfc(-t / 2.0.squareRoot()) / 2 + exp(-t * t / 2) / (2 * .pi).squareRoot()
        }
        return sigma * (integral(edge / sigma) - integral((edge - 1) / sigma))
    }
}
