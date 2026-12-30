package import RenderModel

/// How a material spreads what lies beneath it: the source is halved a few
/// times and brought back through the same sizes, and each step averages a few
/// filtered samples around every pixel.
///
/// Each size is a grid over the whole source. What a pixel comes out as follows
/// from its place on that grid alone, so drawing a part gives the pixels that
/// drawing everything would.
package struct DualKawase: Hashable, Sendable {
    /// How often the source is halved.
    package let levels: Int
    /// How far the samples lie from the pixel, in half pixels of the smaller
    /// image of a step.
    package let offset: Float

    package static let maximumLevels = 8

    package init(levels: Int, offset: Float) {
        precondition((1...Self.maximumLevels).contains(levels), "\(levels) levels")
        precondition(offset >= 0 && offset.isFinite, "an offset of \(offset)")
        self.levels = levels
        self.offset = offset
    }

    /// The same strength where `scale` pixels show what one did.
    ///
    /// Each doubling takes one more level, which keeps the samples as dense as
    /// they were, and the offset makes up the rest. The spread along an axis
    /// grows with the offset and with the root of `4^levels - 1`.
    package func scaled(by scale: Double) -> DualKawase {
        guard scale > 0, scale.isFinite else { return self }
        let doublings = Int((scale * 2.0.squareRoot()).exponent)
        let levels = min(max(self.levels + doublings, 1), Self.maximumLevels)
        func spread(_ levels: Int) -> Double { Double((1 << (2 * levels)) - 1).squareRoot() }
        return DualKawase(
            levels: levels,
            offset: Float(Double(offset) * scale * spread(self.levels) / spread(levels)))
    }

    /// One pass, from an image of one size to one of the next.
    package struct Step: Equatable, Sendable {
        /// The size it samples and the size it draws, counted from the source,
        /// which is 0.
        package let from: Int
        package let to: Int
        /// All it samples, and what it draws, each on the whole grid of its size.
        package let reads: RegionRect
        package let writes: RegionRect

        package var isDescent: Bool { to > from }
    }

    /// Steps that follow each other. The ascent draws into the images of the
    /// descent: a size is read for the last time before the ascent comes back
    /// to it.
    package struct Pyramid: Equatable, Sendable {
        package let blur: DualKawase
        /// All the pixels of each size, the source's own first.
        package let grids: [RegionRect]
        /// In order, the one that draws what is wanted last.
        package let steps: [Step]

        /// The pixels that the first step samples.
        package var reads: RegionRect { steps[0].reads }

        /// The pixels an image of the size `level` has to have for the steps
        /// before the last, whose result goes elsewhere; nil where they need
        /// none.
        package func scratch(at level: Int) -> RegionRect? {
            steps.dropLast().reduce(nil) { held, step in
                guard step.to == level else { return held }
                return held?.union(step.writes) ?? step.writes
            }
        }

        /// How many pixels of the image it samples a pixel of `step` covers.
        package func ratio(of step: Step) -> SIMD2<Float> {
            let (source, destination) = (grids[step.from], grids[step.to])
            return SIMD2(
                Float(source.width) / Float(destination.width),
                Float(source.height) / Float(destination.height))
        }

        /// How far the diagonal samples of `step` lie from the pixel's center
        /// along each axis, in pixels of the image it samples. On the ascent
        /// four more lie twice as far along one axis.
        package func reach(of step: Step) -> SIMD2<Float> {
            step.isDescent
                ? ratio(of: step) * (blur.offset / 2) : SIMD2(repeating: blur.offset / 2)
        }
    }

    /// The steps that draw `area` of the filtered half size of a source `width`
    /// by `height`. All that a frame shows of the source comes from that size,
    /// through `finish`.
    package func pyramid(
        filtering area: RegionRect, width: Int32, height: Int32
    ) -> Pyramid {
        let grids = grids(width: width, height: height)
        precondition(
            !area.isEmpty && area.intersection(grids[1]) == area, "a part outside of the source")
        // Back from what is drawn to what that takes.
        var steps: [Step] = []
        var wanted = area
        func add(from: Int, to: Int) {
            let reads = samples(for: wanted, of: grids[to], from: grids[from], isDescent: to > from)
            steps.append(Step(from: from, to: to, reads: reads, writes: wanted))
            wanted = reads
        }
        for level in 1..<levels { add(from: level + 1, to: level) }
        for level in (0..<levels).reversed() { add(from: level, to: level + 1) }
        return Pyramid(blur: self, grids: grids, steps: steps.reversed())
    }

    /// The last step, which draws `area` of the result from the filtered half
    /// size.
    package func finish(
        writing area: RegionRect, width: Int32, height: Int32
    ) -> Pyramid {
        let step = Step(
            from: 1, to: 0, reads: filtered(under: area, width: width, height: height),
            writes: area)
        return Pyramid(blur: self, grids: grids(width: width, height: height), steps: [step])
    }

    /// All the pixels of the half size of `output`, whatever the blur.
    package static func halfSize(of output: RegionRect) -> RegionRect {
        RegionRect(x: 0, y: 0, width: max(output.width / 2, 1), height: max(output.height / 2, 1))
    }

    /// The pixels of the filtered half size that `area` of the source shows in.
    package func filtered(from area: RegionRect, width: Int32, height: Int32) -> RegionRect {
        let grids = grids(width: width, height: height)
        precondition(
            !area.isEmpty && area.intersection(grids[0]) == area, "a part outside of the source")
        var changed = area
        func follow(from: Int, to: Int) {
            changed = showing(changed, of: grids[from], in: grids[to], isDescent: to > from)
        }
        for level in 0..<levels { follow(from: level, to: level + 1) }
        for level in (1..<levels).reversed() { follow(from: level + 1, to: level) }
        return changed
    }

    /// The pixels of the filtered half size that the last step samples to draw
    /// `area` of the result.
    package func filtered(under area: RegionRect, width: Int32, height: Int32) -> RegionRect {
        let grids = grids(width: width, height: height)
        return samples(for: area, of: grids[0], from: grids[1], isDescent: false)
    }

    /// The pixels of the result that `area` of the filtered half size shows in.
    package func result(from area: RegionRect, width: Int32, height: Int32) -> RegionRect {
        let grids = grids(width: width, height: height)
        return showing(area, of: grids[1], in: grids[0], isDescent: false)
    }

    /// The pixels of each size, the source's own first.
    private func grids(width: Int32, height: Int32) -> [RegionRect] {
        var grids = [RegionRect(x: 0, y: 0, width: width, height: height)]
        for level in 0..<levels { grids.append(Self.halfSize(of: grids[level])) }
        return grids
    }

    /// The pixels of `destination` that sample any of `area` of `source`.
    private func showing(
        _ area: RegionRect, of source: RegionRect, in destination: RegionRect, isDescent: Bool
    ) -> RegionRect {
        let x = Axis(of: destination.width, from: source.width, by: offset, isDescent: isDescent)
            .showing(area.x..<(area.x + area.width))
        let y = Axis(of: destination.height, from: source.height, by: offset, isDescent: isDescent)
            .showing(area.y..<(area.y + area.height))
        return RegionRect(x: x.start, y: y.start, width: x.length, height: y.length)
    }

    /// The pixels of `source` that drawing `area` of `destination` samples.
    private func samples(
        for area: RegionRect, of destination: RegionRect, from source: RegionRect, isDescent: Bool
    ) -> RegionRect {
        let x = Axis(of: destination.width, from: source.width, by: offset, isDescent: isDescent)
            .samples(for: area.x..<(area.x + area.width))
        let y = Axis(of: destination.height, from: source.height, by: offset, isDescent: isDescent)
            .samples(for: area.y..<(area.y + area.height))
        return RegionRect(x: x.start, y: y.start, width: x.length, height: y.length)
    }

    /// What the pixels of a step's destination sample along one axis. The
    /// samples of later pixels never lie before those of earlier ones.
    private struct Axis {
        let destination: Int32
        let source: Int32
        /// How many pixels of the source one of the destination covers.
        let ratio: Double
        let reach: Double
        /// A device places a sample no finer than this.
        static let slack = 1.0 / 256

        init(of destination: Int32, from source: Int32, by offset: Float, isDescent: Bool) {
            self.destination = destination
            self.source = source
            ratio = Double(source) / Double(destination)
            // The straight samples of an ascent lie twice as far as the
            // diagonal ones.
            reach = Double(offset) * (isDescent ? ratio / 2 : 1)
        }

        /// A sample blends the pixels whose centers lie around it.
        private func pixel(_ position: Double) -> Int32 {
            Int32(min(max((position - 0.5).rounded(.down), 0), Double(source - 1)))
        }

        /// The first pixel of the source that drawing `place` samples.
        private func first(for place: Int32) -> Int32 {
            pixel((Double(place) + 0.5) * ratio - reach - Self.slack)
        }

        /// The last one.
        private func last(for place: Int32) -> Int32 {
            pixel((Double(place) + 0.5) * ratio + reach + Self.slack + 1)
        }

        func samples(for places: Range<Int32>) -> (start: Int32, length: Int32) {
            let start = first(for: places.lowerBound)
            return (start, last(for: places.upperBound - 1) - start + 1)
        }

        /// The pixels of the destination that sample any of `pixels`.
        func showing(_ pixels: Range<Int32>) -> (start: Int32, length: Int32) {
            let margin = reach + Self.slack
            let start = earliest(near: (Double(pixels.lowerBound) - 0.5 - margin) / ratio) {
                last(for: $0) >= pixels.lowerBound
            }
            let end = earliest(near: (Double(pixels.upperBound) + 0.5 + margin) / ratio) {
                first(for: $0) >= pixels.upperBound
            }
            return (start, end - start)
        }

        /// The first pixel of the destination that `holds`, which all after it
        /// do. `position` solves for its center. The search from there only
        /// makes up for rounding and for the ends of the source, so it takes
        /// a step or two however large the destination is.
        private func earliest(near position: Double, _ holds: (Int32) -> Bool) -> Int32 {
            var place = Int32(min(max((position - 0.5).rounded(.up), 0), Double(destination)))
            while place > 0 && holds(place - 1) { place -= 1 }
            while place < destination && !holds(place) { place += 1 }
            return place
        }
    }
}
