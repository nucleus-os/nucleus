import FramePlanningTestSupport
import RenderModel
import Testing

@testable import FramePlanning

@Suite struct DualKawaseTests {
    /// Colors with no pattern that a wrong pixel could repeat.
    private static func noise(_ width: Int, _ height: Int) -> ReferenceImage {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
        return ReferenceImage(
            width: width, height: height,
            pixels: (0..<width * height).map { _ in SIMD4(next(), next(), next(), next()) })
    }

    @Test func eachStepReadsWhatItsSamplesBlend() {
        let pyramid = DualKawase(levels: 1, offset: 3).pyramid(
            writing: RegionRect(x: 20, y: 0, width: 10, height: 7), width: 64, height: 7)
        #expect(
            pyramid.grids == [
                RegionRect(x: 0, y: 0, width: 64, height: 7),
                RegionRect(x: 0, y: 0, width: 32, height: 3),
            ])
        // The first pixel's farthest sample lies at 20.5 / 2 - 3 = 7.25 of the
        // half size, between the centers of 6 and 7. The last one's lies at
        // 29.5 / 2 + 3 = 17.75, between those of 17 and 18.
        #expect(
            pyramid.steps == [
                .init(
                    from: 0, to: 1, reads: RegionRect(x: 9, y: 0, width: 32, height: 7),
                    writes: RegionRect(x: 6, y: 0, width: 13, height: 3)),
                .init(
                    from: 1, to: 0, reads: RegionRect(x: 6, y: 0, width: 13, height: 3),
                    writes: RegionRect(x: 20, y: 0, width: 10, height: 7)),
            ])
        #expect(pyramid.reads == RegionRect(x: 9, y: 0, width: 32, height: 7))
    }

    /// Everything a step does not say it reads is left undrawn, and so shows in
    /// whatever wrongly takes it in.
    @Test(arguments: [
        (64, 48, DualKawase(levels: 3, offset: 3)), (61, 37, DualKawase(levels: 3, offset: 3)),
        (90, 70, DualKawase(levels: 2, offset: 3.75)),
        (97, 53, DualKawase(levels: 4, offset: 2.2)), (33, 1, DualKawase(levels: 3, offset: 3)),
        (1, 29, DualKawase(levels: 5, offset: 1)), (40, 30, DualKawase(levels: 2, offset: 0)),
    ])
    func aPartComesOutAsItDoesInTheWhole(width: Int, height: Int, blur: DualKawase) throws {
        let source = Self.noise(width, height)
        let offset = Double(blur.offset)
        let whole = try #require(
            KawaseReference.images(of: source, levels: blur.levels, offset: offset).last)
        let all = RegionRect(x: 0, y: 0, width: Int32(width), height: Int32(height))
        let parts = [
            all, RegionRect(x: 0, y: 0, width: 5, height: 4),
            RegionRect(x: all.width / 2, y: all.height / 3, width: 9, height: 6),
            RegionRect(x: all.width - 3, y: all.height - 7, width: 3, height: 7),
        ].compactMap { $0.intersection(all) }
        for part in parts {
            let pyramid = blur.pyramid(writing: part, width: all.width, height: all.height)
            var images = pyramid.grids.map {
                ReferenceImage(undrawn: Int($0.width), Int($0.height))
            }
            for y in pyramid.reads.y..<pyramid.reads.y + pyramid.reads.height {
                for x in pyramid.reads.x..<pyramid.reads.x + pyramid.reads.width {
                    images[0][Int(x), Int(y)] = source[Int(x), Int(y)]
                }
            }
            for step in pyramid.steps {
                #expect(
                    step.to == 0
                        || pyramid.held(at: step.to).intersection(step.writes) == step.writes)
                if step.isDescent {
                    KawaseReference.descend(
                        images[step.from], into: &images[step.to], area: step.writes,
                        offset: offset)
                } else {
                    KawaseReference.ascend(
                        images[step.from], into: &images[step.to], area: step.writes,
                        offset: offset)
                }
            }
            var wrong = 0
            for y in part.y..<part.y + part.height {
                for x in part.x..<part.x + part.width
                where images[0][Int(x), Int(y)] != whole[Int(x), Int(y)] { wrong += 1 }
            }
            #expect(wrong == 0, "\(part) of \(width)x\(height)")
        }
    }

    @Test func aFlatColorStaysAsItIs() throws {
        let color = SIMD4(0.25, 0.5, 0.125, 0.75)
        let source = ReferenceImage(
            width: 37, height: 21, pixels: Array(repeating: color, count: 37 * 21))
        for image in KawaseReference.images(of: source, levels: 4, offset: 3) {
            #expect(image.pixels.allSatisfy { (($0 - color) * ($0 - color)).sum() < 1e-24 })
        }
    }

    /// How far a dot spreads along an axis, as a standard deviation. That
    /// depends on where the dot lies on the smallest grid, so this takes the
    /// mean over places on it.
    private static func spread(_ blur: DualKawase) throws -> Double {
        let (width, places) = (1536, 8)
        var variance = 0.0
        for place in 0..<places {
            var source = ReferenceImage(
                width: width, height: 1, pixels: Array(repeating: SIMD4(), count: width))
            source[width / 2 + place * (1 << blur.levels) / places, 0] = SIMD4(repeating: 1)
            let row = try #require(
                KawaseReference.images(
                    of: source, levels: blur.levels, offset: Double(blur.offset)
                ).last)
            let shares = row.pixels.enumerated().map { (x: Double($0.offset), share: $0.element.x) }
            let whole = shares.reduce(0) { $0 + $1.share }
            let center = shares.reduce(0) { $0 + $1.x * $1.share } / whole
            variance +=
                shares.reduce(0) { $0 + ($1.x - center) * ($1.x - center) * $1.share } / whole
        }
        return (variance / Double(places)).squareRoot()
    }

    @Test(arguments: [DualKawase(levels: 2, offset: 3), DualKawase(levels: 3, offset: 3)])
    func aMaterialSpreadsAsFarAtEveryScale(blur: DualKawase) throws {
        #expect(blur.scaled(by: 1) == blur)
        let one = try Self.spread(blur)
        for scale in [1.25, 1.5, 1.75, 2, 2.5, 3] {
            let points = try Self.spread(blur.scaled(by: scale)) / scale
            #expect(abs(points / one - 1) < 0.03, "\(points) points at \(scale), and \(one) at 1")
        }
    }

    @Test func aScaleKeepsWithinTheLevelsThereAre() {
        let blur = DualKawase(levels: 1, offset: 3)
        #expect(blur.scaled(by: 0.25).levels == 1)
        #expect(DualKawase(levels: 8, offset: 3).scaled(by: 4).levels == 8)
        #expect(blur.scaled(by: 0) == blur)
    }
}
