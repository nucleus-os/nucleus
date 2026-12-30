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
        let blur = DualKawase(levels: 1, offset: 3)
        let part = RegionRect(x: 20, y: 0, width: 10, height: 7)
        let finish = blur.finish(writing: part, width: 64, height: 7)
        let pyramid = blur.pyramid(filtering: finish.reads, width: 64, height: 7)
        let grids = [
            RegionRect(x: 0, y: 0, width: 64, height: 7),
            RegionRect(x: 0, y: 0, width: 32, height: 3),
        ]
        #expect(pyramid.grids == grids && finish.grids == grids)
        // The first pixel's farthest sample lies at 20.5 / 2 - 3 = 7.25 of the
        // half size, between the centers of 6 and 7. The last one's lies at
        // 29.5 / 2 + 3 = 17.75, between those of 17 and 18.
        #expect(
            pyramid.steps + finish.steps == [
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
            let finish = blur.finish(writing: part, width: all.width, height: all.height)
            let pyramid = blur.pyramid(
                filtering: finish.reads, width: all.width, height: all.height)
            var images = pyramid.grids.map {
                ReferenceImage(undrawn: Int($0.width), Int($0.height))
            }
            for y in pyramid.reads.y..<pyramid.reads.y + pyramid.reads.height {
                for x in pyramid.reads.x..<pyramid.reads.x + pyramid.reads.width {
                    images[0][Int(x), Int(y)] = source[Int(x), Int(y)]
                }
            }
            for step in pyramid.steps + finish.steps {
                let isScratch = step != pyramid.steps.last && step != finish.steps.last
                #expect(
                    !isScratch
                        || pyramid.scratch(at: step.to)?.intersection(step.writes) == step.writes)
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

    /// Repairing the filtered half size where a change shows, from a source
    /// drawn only where that is read, gives what filtering everything does.
    @Test(arguments: [
        (64, 48, DualKawase(levels: 3, offset: 3)), (61, 37, DualKawase(levels: 2, offset: 3)),
        (90, 70, DualKawase(levels: 2, offset: 3.75)), (97, 53, DualKawase(levels: 1, offset: 3)),
        (33, 1, DualKawase(levels: 3, offset: 3)), (1, 29, DualKawase(levels: 5, offset: 1)),
        (40, 30, DualKawase(levels: 2, offset: 0)), (400, 300, DualKawase(levels: 2, offset: 3)),
    ])
    func aChangeShowsOnlyWhereItIsFollowedTo(width: Int, height: Int, blur: DualKawase) {
        let offset = Double(blur.offset)
        /// The half size once it has been filtered, by the reference alone.
        func filtered(_ source: ReferenceImage) -> ReferenceImage {
            let images = KawaseReference.images(of: source, levels: blur.levels, offset: offset)
            return images[images.count - 2]
        }
        let all = RegionRect(x: 0, y: 0, width: Int32(width), height: Int32(height))
        let before = Self.noise(width, height)
        let old = filtered(before)
        for change in [
            RegionRect(x: 0, y: 0, width: 1, height: 1),
            RegionRect(x: all.width / 2, y: all.height / 3, width: 7, height: 2),
            RegionRect(x: all.width - 1, y: all.height - 1, width: 1, height: 1),
        ].compactMap({ $0.intersection(all) }) {
            var after = before
            for y in change.y..<change.y + change.height {
                for x in change.x..<change.x + change.width {
                    after[Int(x), Int(y)] = SIMD4(repeating: 1) - before[Int(x), Int(y)]
                }
            }
            let new = filtered(after)
            let area = blur.filtered(from: change, width: all.width, height: all.height)
            let pyramid = blur.pyramid(filtering: area, width: all.width, height: all.height)
            #expect(pyramid.steps.last?.writes == area && pyramid.steps.last?.to == 1)

            var images = pyramid.grids.map {
                ReferenceImage(undrawn: Int($0.width), Int($0.height))
            }
            for y in pyramid.reads.y..<pyramid.reads.y + pyramid.reads.height {
                for x in pyramid.reads.x..<pyramid.reads.x + pyramid.reads.width {
                    images[0][Int(x), Int(y)] = after[Int(x), Int(y)]
                }
            }
            for step in pyramid.steps {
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
            var (missed, wrong) = (0, 0)
            for y in 0..<new.height {
                for x in 0..<new.width {
                    let pixel = RegionRect(x: Int32(x), y: Int32(y), width: 1, height: 1)
                    if area.intersection(pixel) != nil {
                        if images[1][x, y] != new[x, y] { wrong += 1 }
                    } else if old[x, y] != new[x, y] {
                        missed += 1
                    }
                }
            }
            #expect(missed == 0, "\(change) of \(width)x\(height) shows outside \(area)")
            #expect(wrong == 0, "\(change) of \(width)x\(height)")
        }
    }

    /// Where filtered pixels show is exactly where drawing samples them, at
    /// both ends of an output and between them.
    @Test(arguments: [
        (64, 48, Float(3)), (61, 37, 3), (97, 53, 2.2), (90, 70, 3.75), (40, 30, 0), (33, 1, 3),
        (1, 29, 1), (7, 5, 40),
    ])
    func filteredPixelsShowWhereTheyAreSampled(width: Int32, height: Int32, offset: Float) {
        let blur = DualKawase(levels: 1, offset: offset)
        let half = DualKawase.halfSize(of: RegionRect(x: 0, y: 0, width: width, height: height))
        for x in 0..<half.width {
            for length in Set([1, min(5, half.width - x), half.width - x]) {
                let area = RegionRect(x: x, y: 0, width: length, height: half.height)
                let sampling = (0..<width).filter {
                    blur.filtered(
                        under: RegionRect(x: $0, y: 0, width: 1, height: height),
                        width: width, height: height
                    ).intersection(area) != nil
                }
                let shown = blur.result(from: area, width: width, height: height)
                #expect(Array(shown.x..<shown.x + shown.width) == sampling, "\(area)")
                #expect(shown.y == 0 && shown.height == height)
            }
        }
    }

    /// A small change under a large material leaves most of it alone.
    @Test func aChangeReachesNoFartherThanTheBlur() {
        let area = DualKawase(levels: 2, offset: 3).filtered(
            from: RegionRect(x: 1000, y: 500, width: 20, height: 20), width: 3840, height: 2160)
        #expect(area.intersection(RegionRect(x: 505, y: 255, width: 1, height: 1)) != nil)
        #expect(area.width <= 60 && area.height <= 60, "\(area)")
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
