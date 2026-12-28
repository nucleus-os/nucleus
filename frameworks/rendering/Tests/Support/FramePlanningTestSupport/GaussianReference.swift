package import FramePlanning
import Foundation
package import RenderModel

/// Gaussian blurs worked out apart from any renderer, for a source whose
/// outermost pixels go on past its edges.
package enum GaussianReference {
    /// `source` blurred by all the weights that matter in double precision.
    package static func blurred(_ source: ReferenceImage, sigma: Double) -> ReferenceImage {
        let radius = Int((7 * sigma).rounded(.up))
        let weights = weights(sigma: sigma, radius: radius)
        func pass(_ image: ReferenceImage, alongRows: Bool) -> ReferenceImage {
            var result = image
            let length = alongRows ? image.width : image.height
            for row in 0..<image.height {
                for column in 0..<image.width {
                    var sum = SIMD4<Double>()
                    for (index, weight) in weights.enumerated() {
                        let at = (alongRows ? column : row) + index - radius
                        let near = min(max(at, 0), length - 1)
                        sum += weight * (alongRows ? image[near, row] : image[column, near])
                    }
                    result[column, row] = sum
                }
            }
            return result
        }
        return pass(pass(source, alongRows: true), alongRows: false)
    }

    /// `area` of `source` blurred by the steps of `blur`, each of which has
    /// only the pixels it says it samples.
    package static func stepped(
        _ source: ReferenceImage, by blur: GaussianBlur, area: RegionRect
    ) -> ReferenceImage {
        let output = RegionRect(
            x: 0, y: 0, width: Int32(source.width), height: Int32(source.height))
        let steps = blur.steps(drawing: area, of: output)
        let radius = Int(blur.radius)
        let weights = weights(sigma: blur.remainder, radius: radius)
        var bounds = steps[0].reads
        var held = part(bounds) { source[$0, $1] }
        for step in steps {
            precondition(step.reads == bounds, "\(step) samples other than what is there")
            let (last, reads) = (held, bounds)
            func pixel(_ x: Int, _ y: Int) -> SIMD4<Double> {
                last[
                    min(max(x - Int(reads.x), 0), last.width - 1),
                    min(max(y - Int(reads.y), 0), last.height - 1)]
            }
            held = part(step.writes) { x, y in
                var sum = SIMD4<Double>()
                switch step.kind {
                case .halve:
                    for (row, down) in [1.0, 3, 3, 1].enumerated() {
                        for (column, across) in [1.0, 3, 3, 1].enumerated() {
                            let weight = down * across / 64
                            sum += weight * pixel(2 * x - 1 + column, 2 * y - 1 + row)
                        }
                    }
                case .alongRows:
                    for (index, weight) in weights.enumerated() {
                        sum += weight * pixel(x + index - radius, y)
                    }
                case .alongColumns:
                    for (index, weight) in weights.enumerated() {
                        sum += weight * pixel(x, y + index - radius)
                    }
                }
                return sum
            }
            bounds = step.writes
        }
        let (last, drawn) = (held, bounds)
        func pixel(_ x: Int, _ y: Int) -> SIMD4<Double> {
            last[x - Int(drawn.x), y - Int(drawn.y)]
        }
        let ratio = Double(1 << blur.levels)
        return part(area) { x, y in
            if blur.levels == 0 { return pixel(x, y) }
            let across = spline(at: (Double(x) + 0.5) / ratio - 0.5)
            let down = spline(at: (Double(y) + 0.5) / ratio - 0.5)
            var sum = SIMD4<Double>()
            for (row, vertical) in down.weights.enumerated() {
                for (column, horizontal) in across.weights.enumerated() {
                    let weight = vertical * horizontal
                    sum += weight * pixel(across.first + column, down.first + row)
                }
            }
            return sum
        }
    }

    /// The four pixels that a cubic B-spline blends at `position`, where a
    /// pixel's center is a whole number.
    private static func spline(at position: Double) -> (first: Int, weights: [Double]) {
        let before = position.rounded(.down)
        let t = position - before
        let rest = 1 - t
        let weights: [Double] = [
            rest * rest * rest, 3 * t * t * t - 6 * t * t + 4,
            3 * rest * rest * rest - 6 * rest * rest + 4, t * t * t,
        ]
        return (Int(before) - 1, weights.map { $0 / 6 })
    }

    private static func weights(sigma: Double, radius: Int) -> [Double] {
        let weights = (-radius...radius).map { at in
            exp(-Double(at * at) / (2 * sigma * sigma))
        }
        let sum = weights.reduce(0, +)
        return weights.map { $0 / sum }
    }

    private static func part(
        _ area: RegionRect, _ color: (Int, Int) -> SIMD4<Double>
    ) -> ReferenceImage {
        var pixels: [SIMD4<Double>] = []
        pixels.reserveCapacity(Int(area.width) * Int(area.height))
        for y in Int(area.y)..<Int(area.y + area.height) {
            for x in Int(area.x)..<Int(area.x + area.width) { pixels.append(color(x, y)) }
        }
        return ReferenceImage(width: Int(area.width), height: Int(area.height), pixels: pixels)
    }
}
