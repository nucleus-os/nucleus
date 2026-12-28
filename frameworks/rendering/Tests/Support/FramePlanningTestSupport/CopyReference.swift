package import FramePlanning

/// What copies of an output hold, by the pixels it shows.
package struct CopyReference {
    /// The output's pixels, in the order of the copies' channels.
    private let shown: [UInt8]
    private let width: Int
    private let height: Int

    package struct Result {
        /// How many pixels were checked, and how many of them are wrong.
        package var compared = 0
        package var wrong = 0
        /// The first wrong one.
        package var first = ""
        /// How many show the pointer.
        package var pointed = 0
    }

    package init(_ shown: [UInt8], width: Int) {
        self.shown = shown
        self.width = width
        height = shown.count / 4 / width
    }

    private func pixel(_ x: Int, _ y: Int) -> [UInt8] {
        let at = (y * width + x) * 4
        return Array(shown[at..<at + 4])
    }

    private static func isClose(_ one: [UInt8], _ other: [UInt8], within tolerance: Int) -> Bool {
        zip(one, other).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
    }

    /// Check a copy of `source`, or of the whole output. One of another size is
    /// checked where the output has a single color around, which every filter
    /// keeps, and only tells there whether the pointer changed anything.
    /// `pointer` gives the premultiplied pixel over one of the output's.
    package func check(
        _ copy: [UInt8], width: Int, height: Int, of source: FrameCopyRegion? = nil,
        pointer: (_ x: Int, _ y: Int) -> [UInt8]? = { _, _ in nil }
    ) -> Result {
        let source =
            source
            ?? FrameCopyRegion(x: 0, y: 0, width: Int32(self.width), height: Int32(self.height))
        let isSameSize = width == Int(source.width) && height == Int(source.height)
        var result = Result()
        guard copy.count == width * height * 4 else {
            return Result(compared: 0, wrong: 1, first: "\(copy.count) bytes")
        }
        for y in 0..<height {
            for x in 0..<width {
                let column = Int(source.x) + (2 * x + 1) * Int(source.width) / (2 * width)
                let row = Int(source.y) + (2 * y + 1) * Int(source.height) / (2 * height)
                let at = (y * width + x) * 4
                let taken = Array(copy[at..<at + 4])
                var expected = pixel(column, row)
                if isSameSize {
                    if let over = pointer(column, row) {
                        let share = 1 - Double(over[3]) / 255
                        expected = zip(over, expected).map {
                            UInt8((Double($0) + Double($1) * share).rounded())
                        }
                        result.pointed += 1
                    }
                } else {
                    let around = (max(row - 2, 0)...min(row + 2, self.height - 1)).flatMap { y in
                        (max(column - 2, 0)...min(column + 2, self.width - 1)).map { ($0, y) }
                    }
                    if around.contains(where: { pointer($0.0, $0.1) != nil }) {
                        if !Self.isClose(taken, expected, within: 10) { result.pointed += 1 }
                        continue
                    }
                    guard around.allSatisfy({ pixel($0.0, $0.1) == expected }) else { continue }
                }
                result.compared += 1
                guard !Self.isClose(taken, expected, within: 2) else { continue }
                if result.wrong == 0 {
                    result.first = "(\(x), \(y)) is \(taken), expected \(expected)"
                }
                result.wrong += 1
            }
        }
        return result
    }
}
