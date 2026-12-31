import Testing

@testable import RenderModel

@Suite("Region algebra")
struct RegionTests {
    @Test func singleBoxOperationsMatchTheGeneralSweep() {
        let a = RegionRect(x: 0, y: 0, width: 4, height: 4)
        let lhs = Region(a)
        for y in -3...5 {
            for x in -3...5 {
                for side: Int32 in [0, 2, 4, 6] {
                    let b = RegionRect(x: Int32(x), y: Int32(y), width: side, height: side)
                    let rhs = Region(b)
                    var difference = lhs
                    let accepted = difference.apply(b, subtracting: true, maximum: 4)
                    #expect(accepted)
                    #expect(lhs.subtracting(rhs) == difference)
                    #expect(lhs.union(rhs) == Region(rectangles: [a, b]))
                    #expect(lhs.intersection(rhs) == lhs.subtracting(difference))
                    #expect(rhs.contains(a) == difference.isEmpty)
                }
            }
        }
    }

    @Test func aRegionWithManyBandsCanSeparateThenRejoin() {
        let rect = RegionRect(x: -5, y: -6, width: 18, height: 20)
        let holes = (0..<6).map { RegionRect(x: 2, y: Int32($0 * 2), width: 3, height: 1) }
        let cut = Region(rectangles: holes)
        let expected = Region(rect)
        let rest = expected.subtracting(cut)
        #expect(rest.intersection(cut).isEmpty)
        #expect(rest.union(cut) == expected)
        #expect(expected.subtracting(rest) == cut)
    }

    @Test("union coalesces adjacent coverage")
    func unionCoalesces() {
        var region = Region(RegionRect(x: 0, y: 0, width: 10, height: 10))
        region.formUnion(RegionRect(x: 10, y: 0, width: 10, height: 10))

        #expect(region.rectangles == [RegionRect(x: 0, y: 0, width: 20, height: 10)])
    }

    @Test("subtract produces exact disjoint coverage")
    func subtractIsExact() {
        var region = Region(RegionRect(x: 0, y: 0, width: 20, height: 20))
        region.subtract(RegionRect(x: 5, y: 5, width: 10, height: 10))

        #expect(region.contains(x: 2, y: 2))
        #expect(!region.contains(x: 10, y: 10))
        #expect(region.contains(x: 18, y: 18))
        #expect(region.rectangleCount == 4)
    }

    @Test("later union fills subtracted coverage")
    func unionFillsHole() {
        var region = Region(RegionRect(x: 0, y: 0, width: 20, height: 20))
        let hole = RegionRect(x: 5, y: 5, width: 10, height: 10)
        region.subtract(hole)
        region.formUnion(hole)

        #expect(region.rectangles == [RegionRect(x: 0, y: 0, width: 20, height: 20)])
        #expect(region.contains(RegionRect(x: 0, y: 0, width: 20, height: 20)))
    }

    @Test("intersection clips coverage")
    func intersectionClips() {
        let lhs = Region(RegionRect(x: -10, y: -10, width: 20, height: 20))
        let rhs = Region(RegionRect(x: 0, y: 0, width: 20, height: 20))

        #expect(lhs.intersection(rhs).rectangles == [RegionRect(x: 0, y: 0, width: 10, height: 10)])
    }

    @Test("damage complexity fallback remains conservative")
    func conservativeFallback() {
        let region = Region(rectangles: [
            RegionRect(x: 0, y: 0, width: 2, height: 2),
            RegionRect(x: 10, y: 10, width: 2, height: 2),
        ])
        let simplified = region.bounded(to: 1)

        #expect(simplified.rectangles == [RegionRect(x: 0, y: 0, width: 12, height: 12)])
        #expect(region.bounded(to: 2) == region)
    }

    @Test(arguments: [2, 6], [true, false])
    func boundedSpansPreserveTheGapsBetweenStrips(_ columns: Int, _ vertical: Bool) {
        var cells: [RegionRect] = []
        func box(_ x: Int, _ y: Int) -> RegionRect {
            RegionRect(x: Int32(vertical ? x : y), y: Int32(vertical ? y : x), width: 4, height: 4)
        }
        for row in 0..<60 {
            for column in 0..<columns { cells.append(box(column * 32, row * 6)) }
        }
        cells.append(box(6, 380))
        let changes = Region(rectangles: cells)
        let repair = changes.bounded(to: 16)
        #expect(changes.subtracting(repair).isEmpty)
        #expect(repair.rectangleCount <= 16)
        // Row neighbors may already win by leaving small gaps unfilled.
        let covered = repair.rectangles.reduce(0) { $0 + Int($1.width * $1.height) }
        #expect(covered <= columns * 4 * 358 + 16)
        #expect(!repair.contains(x: 12, y: 12))
        #expect(repair == Region(rectangles: cells.reversed()).bounded(to: 16))
    }

    @Test("a bounded region joins neighbors, not opposite corners")
    func boundedJoinsNeighbors() {
        let near = [
            RegionRect(x: 0, y: 0, width: 4, height: 4),
            RegionRect(x: 6, y: 0, width: 4, height: 4),
        ]
        let far = RegionRect(x: 900, y: 900, width: 4, height: 4)
        #expect(
            Region(rectangles: near + [far]).bounded(to: 2).rectangles
                == [RegionRect(x: 0, y: 0, width: 10, height: 4), far])
    }
}

extension RegionTests {
    @Test func aWideUnionKeepsEveryRepresentablePixel() {
        var region = Region(RegionRect(x: -.max, y: 0, width: .max, height: 1))
        region.formUnion(RegionRect(x: 0, y: 0, width: .max, height: 1))
        #expect(region.contains(x: -1, y: 0))
        #expect(region.contains(x: 1, y: 0))
        #expect(region.rectangleCount == 2)
    }
}

extension RegionTests {
    @Test func fragmentationRejectsTheWholeEditAtTheLimit() {
        let row = RegionRect(x: 0, y: 0, width: 31, height: 1)
        var region = Region(row)
        for x in stride(from: 1, through: 13, by: 2) {
            let cut = RegionRect(x: Int32(x), y: 0, width: 1, height: 1)
            let accepted = region.apply(cut, subtracting: true, maximum: 8)
            #expect(accepted)
        }
        #expect(region.rectangleCount == 8)
        let snapshot = region
        let accepted = region.apply(
            RegionRect(x: 15, y: 0, width: 1, height: 1), subtracting: true, maximum: 8)
        #expect(!accepted)
        #expect(region == snapshot)
        let filled = region.apply(row, subtracting: false, maximum: 8)
        #expect(filled)
        #expect(region == Region(row))
    }

    /// However many rectangles there are and however they overlap, their union
    /// is the one that adding each to the last makes, and bounding it keeps it.
    @Test func aUnionOfManyIsThatOfOneAfterAnother() {
        var seed: UInt64 = 0xace5
        func draw(_ bound: Int32) -> Int32 {
            seed = seed &* 6364136223846793005 &+ 1
            return Int32(seed >> 33) % bound
        }
        for count in [0, 1, 2, 5, 40, 300] {
            for side: Int32 in [30, 400] {
                let rects = (0..<count).map { _ in
                    RegionRect(
                        x: draw(side) - 9, y: draw(side) - 9, width: draw(24), height: draw(24))
                }
                var one = Region()
                for rect in rects { one.formUnion(rect) }
                let many = Region(rectangles: rects)
                #expect(many == one)
                #expect(many.translated(x: -7, y: 11).translated(x: 7, y: -11) == many)

                let bounded = many.bounded(to: 16)
                #expect(bounded.rectangleCount <= 16)
                #expect(many.subtracting(bounded).isEmpty)
                let pixels = bounded.rectangles.reduce(0) { $0 + Int($1.width) * Int($1.height) }
                let covered = Region(rectangles: bounded.rectangles).rectangles
                    .reduce(0) { $0 + Int($1.width) * Int($1.height) }
                #expect(pixels == covered)
            }
        }
    }

    @Test func sweepMatchesAnIndependentPixelGridAfterEveryMutation() {
        var region = Region()
        var grid = [Bool](repeating: false, count: 256)
        var seed: UInt64 = 0xace5
        func draw(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % bound
        }
        for _ in 0..<300 {
            let x = draw(16), y = draw(16)
            let w = 1 + draw(16 - x), h = 1 + draw(16 - y)
            let subtract = draw(2) == 1
            let rect = RegionRect(x: Int32(x), y: Int32(y), width: Int32(w), height: Int32(h))
            let box = Region(rect)
            let clipped = Region(rectangles: region.rectangles.compactMap { $0.intersection(rect) })
            #expect(region.intersection(box) == clipped)
            #expect(box.intersection(region) == clipped)
            let difference = region.subtracting(box)
            let accepted = region.apply(rect, subtracting: subtract, maximum: 256)
            if subtract { #expect(region == difference) }
            #expect(accepted)
            for j in y..<(y + h) { for i in x..<(x + w) { grid[j * 16 + i] = !subtract } }
            let observed = grid.indices.map {
                region.contains(x: Double($0 % 16), y: Double($0 / 16))
            }
            #expect(observed == grid)
        }
    }
}
