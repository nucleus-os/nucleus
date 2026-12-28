import Foundation
import FramePlanningTestSupport
import RenderModel
import Testing

@testable import FramePlanning

@Suite struct GaussianBlurTests {
    private static let sigmas = [0.5, 1, 3, 4, 4.01, 6, 8, 8.01, 13, 20, 40, 64]

    /// Black and white in the patterns that a blur gets wrong most easily: one
    /// bright pixel, an edge, stripes as fine as there are, and noise.
    private static func sources(_ width: Int, _ height: Int) -> [(String, ReferenceImage)] {
        func image(_ value: (Int, Int) -> Double) -> ReferenceImage {
            var pixels: [SIMD4<Double>] = []
            for y in 0..<height {
                for x in 0..<width { pixels.append(SIMD4(repeating: value(x, y))) }
            }
            return ReferenceImage(width: width, height: height, pixels: pixels)
        }
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state % 2 == 0 ? 0 : 1
        }
        return [
            ("pixel", image { x, y in x == width / 3 && y == height / 2 ? 1 : 0 }),
            ("edge", image { x, _ in x < width / 2 ? 0 : 1 }),
            ("corner", image { x, y in x + y < 9 ? 1 : 0 }),
            ("stripes", image { x, _ in x % 2 == 0 ? 0 : 1 }),
            ("wider stripes", image { _, y in y % 5 < 2 ? 0 : 1 }),
            ("noise", image { _, _ in random() }),
        ]
    }

    /// The variances of the steps add up, so what comes out is the Gaussian
    /// that was asked for, within a fifth of a step of eight bits.
    @Test(arguments: sigmas) func theStepsMakeTheGaussianChosen(sigma: Double) throws {
        let blur = try #require(GaussianBlur(sigma: sigma))
        // The widest see little but the edges whatever the size.
        for (width, height) in sigma < 10 ? [(97, 64), (30, 41), (1, 23)] : [(30, 41), (1, 23)] {
            let output = RegionRect(x: 0, y: 0, width: Int32(width), height: Int32(height))
            for (name, source) in Self.sources(width, height) {
                let wanted = GaussianReference.blurred(source, sigma: sigma)
                let made = GaussianReference.stepped(source, by: blur, area: output)
                let error = zip(made.pixels, wanted.pixels).map { abs($0.x - $1.x) }.max() ?? 0
                #expect(
                    error * 255 < 0.2, "\(name), \(width)×\(height): off by \(error * 255)")
            }
        }
    }

    /// Every step stays within what the device samples cheaply, and no halving
    /// is wasted.
    @Test func aWiderBlurHalvesTheSourceMoreOften() throws {
        let levels = try Self.sigmas.map { try #require(GaussianBlur(sigma: $0)).levels }
        #expect(levels == [0, 0, 0, 0, 1, 1, 1, 2, 2, 3, 4, 4])
        for sigma in stride(from: 0.05, through: 300, by: 0.35) {
            let blur = try #require(GaussianBlur(sigma: sigma))
            #expect(blur.radius >= 1 && blur.radius <= 14)
            #expect(blur.levels == 0 || blur.remainder > 1.8)
        }
        #expect(GaussianBlur(sigma: 0) == nil)
        #expect(GaussianBlur(sigma: -1) == nil)
        #expect(GaussianBlur(sigma: .nan) == nil)
    }

    /// Blended between two pixels, each sample weighs both as the Gaussian
    /// does, and a record has room for all of them.
    @Test func theSamplesWeighEveryPixelAsTheGaussianDoes() throws {
        for sigma in [0.04, 0.2] + Self.sigmas {
            let blur = try #require(GaussianBlur(sigma: sigma))
            let samples = blur.samples
            #expect(samples.pairs.count <= 7)
            var weights = [Int: Double]()
            weights[0] = Double(samples.center)
            for (index, pair) in samples.pairs.enumerated() {
                let near = 2 * index + 1
                let part = Double(pair.x) - Double(near)
                #expect(part >= 0 && part <= 0.5, "σ \(sigma) samples \(pair)")
                weights[near] = Double(pair.y) * (1 - part)
                weights[near + 1] = Double(pair.y) * part
            }
            let total = weights.reduce(0) { $0 + ($1.key == 0 ? 1 : 2) * $1.value }
            #expect(abs(total - 1) < 1e-6)
            let center = try #require(weights[0])
            for at in 1...Int(blur.radius) {
                let exact = exp(-Double(at * at) / (2 * blur.remainder * blur.remainder))
                #expect(abs(weights[at, default: 0] / center - exact) < 1e-6, "σ \(sigma), \(at)")
            }
        }
    }

    /// A part drawn alone has the pixels that drawing everything gives it, from
    /// no more than what its steps say they sample.
    @Test(arguments: sigmas) func aPartIsDrawnAsTheWholeIs(sigma: Double) throws {
        let blur = try #require(GaussianBlur(sigma: sigma))
        let (width, height) = (97, 64)
        let output = RegionRect(x: 0, y: 0, width: Int32(width), height: Int32(height))
        let source = Self.sources(width, height)[5].1
        let whole = GaussianReference.stepped(source, by: blur, area: output)
        for area in [
            RegionRect(x: 0, y: 0, width: 1, height: 1),
            RegionRect(x: 96, y: 63, width: 1, height: 1),
            RegionRect(x: 33, y: 17, width: 20, height: 9),
            RegionRect(x: 0, y: 40, width: 97, height: 3),
        ] {
            let part = GaussianReference.stepped(source, by: blur, area: area)
            var error = 0.0
            for y in 0..<part.height {
                for x in 0..<part.width {
                    let same = whole[x + Int(area.x), y + Int(area.y)]
                    error = max(error, abs(part[x, y].x - same.x))
                }
            }
            #expect(error < 1e-12, "\(area)")
            let reads = blur.reads(for: area, of: output)
            #expect(reads.intersection(output) == reads)
            #expect(reads.intersection(area) == area)
        }
    }
}
