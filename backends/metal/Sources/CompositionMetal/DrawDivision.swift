internal import FrameExecution

/// The draws that a frame's batches take on Metal.
///
/// A few quads cover most of a window. Each of those is drawn alone, where its
/// pixels cost least, and small ones together. Only the rim of a large quad
/// needs the coverage of its edges and mask, so its middle is drawn without.
struct DrawDivision {
    struct Draw {
        let shader: CompositionPipelines.Shader
        let records: Range<Int>
    }

    /// Records of parts of quads. They are numbered on from the frame's own.
    private(set) var parts: [FrameDraws.Quad] = []
    private var draws: [Draw] = []
    /// Where the draws of each batch end.
    private var ends: [Int] = []

    /// The draws of one batch, in order.
    subscript(batch: Int) -> ArraySlice<Draw> {
        draws[(batch == 0 ? 0 : ends[batch - 1])..<ends[batch]]
    }

    mutating func divide(_ frame: FrameDraws) {
        parts.removeAll(keepingCapacity: true)
        draws.removeAll(keepingCapacity: true)
        ends.removeAll(keepingCapacity: true)
        for batch in frame.batches {
            let all = batch.first..<(batch.first + batch.count)
            switch batch.program {
            case .glyph: draws.append(Draw(shader: .glyph, records: all))
            case .shrunk: draws.append(Draw(shader: .shrunk, records: all))
            case .shape: draws.append(Draw(shader: .shape, records: all))
            case .shadow: draws.append(Draw(shader: .shadow, records: all))
            case .styled: draws.append(Draw(shader: .styled, records: all))
            // These cover many pixels, and hardly ever share a batch.
            case .decoded: alone(.decoded, all)
            case .descend: alone(.descend, all)
            case .ascend: alone(.ascend, all)
            case .glass: alone(.glass, all)
            case .halve: alone(.halve, all)
            case .gaussian: alone(.gaussian, all)
            case .enlarge: alone(.enlarge, all)
            case .convert: draws.append(Draw(shader: .convert, records: all))
            case .fill, .quad: divide(all, of: frame.quads)
            }
            ends.append(draws.count)
        }
    }

    private mutating func alone(_ shader: CompositionPipelines.Shader, _ all: Range<Int>) {
        for index in all { draws.append(Draw(shader: shader, records: index..<(index + 1))) }
    }

    private mutating func divide(_ all: Range<Int>, of quads: [FrameDraws.Quad]) {
        var first = all.lowerBound
        var areCopies = true
        for index in all {
            let quad = quads[index]
            guard Self.isLarge(quad.area) else {
                areCopies = areCopies && Self.isCopy(quad)
                continue
            }
            if first < index {
                draws.append(Draw(shader: areCopies ? .copy : .quad, records: first..<index))
            }
            append(quad, at: index, numberingFrom: quads.count)
            first = index + 1
            areCopies = true
        }
        if first < all.upperBound {
            draws.append(
                Draw(shader: areCopies ? .copy : .quad, records: first..<all.upperBound))
        }
    }

    private mutating func append(
        _ quad: FrameDraws.Quad, at index: Int, numberingFrom base: Int
    ) {
        guard let middle = Self.middle(of: quad) else {
            draws.append(Draw(shader: Self.shader(for: quad), records: index..<(index + 1)))
            return
        }
        let start = base + parts.count
        var part = quad
        part.area = middle
        part.features.subtract([.edges, .mask])
        parts.append(part)
        draws.append(Draw(shader: Self.shader(for: part), records: start..<(start + 1)))

        part = quad
        let area = quad.area
        for rim in [
            SIMD4(area.x, area.y, area.z, middle.y), SIMD4(area.x, middle.w, area.z, area.w),
            SIMD4(area.x, middle.y, middle.x, middle.w),
            SIMD4(middle.z, middle.y, area.z, middle.w),
        ] where rim.x < rim.z && rim.y < rim.w {
            part.area = rim
            parts.append(part)
        }
        let end = base + parts.count
        if start + 1 < end { draws.append(Draw(shader: .quad, records: (start + 1)..<end)) }
    }

    private static func isLarge(_ area: SIMD4<Float>) -> Bool {
        let size = area.highHalf - area.lowHalf
        return size.x > 0 && size.y > 0 && size.x * size.y >= 65_536
    }

    /// The pixels that a quad's edges and mask leave whole, when they are
    /// enough to draw apart. The shaders give each of them a coverage of one.
    private static func middle(of quad: FrameDraws.Quad) -> SIMD4<Float>? {
        guard !quad.features.isDisjoint(with: [.edges, .mask]) else { return nil }
        var low = quad.area.lowHalf
        var high = quad.area.highHalf
        func stay(inside rect: SIMD4<Float>, rows: Float) {
            low = pointwiseMax(low, (rect.lowHalf + SIMD2(0, rows)).rounded(.up))
            high = pointwiseMin(high, (rect.highHalf - SIMD2(0, rows)).rounded(.down))
        }
        if quad.features.contains(.edges) { stay(inside: quad.edges, rows: 0) }
        if quad.features.contains(.mask) { stay(inside: quad.mask, rows: quad.radii.max()) }
        let middle = SIMD4(lowHalf: low, highHalf: high)
        return isLarge(middle) ? middle : nil
    }

    private static func shader(for quad: FrameDraws.Quad) -> CompositionPipelines.Shader {
        quad.features.isEmpty ? .fill : isCopy(quad) ? .copy : .lone
    }

    // Building this OptionSet across the module boundary allocates per quad.
    private static let copyFeatures: FrameDraws.Features = [.image, .exact]

    private static func isCopy(_ quad: FrameDraws.Quad) -> Bool {
        guard quad.features == copyFeatures, quad.color == SIMD4(repeating: 1),
            quad.column.lowHalf == SIMD2(1, 0), quad.row.lowHalf == SIMD2(0, 1)
        else { return false }
        // The other shaders stay within these texels.
        let (x, y) = (quad.column.z, quad.row.z)
        let texels = quad.area + SIMD4(x, y, x, y) + SIMD4(0.5, 0.5, -0.5, -0.5)
        return texels.x >= quad.texels.x && texels.y >= quad.texels.y
            && texels.z <= quad.texels.z && texels.w <= quad.texels.w
    }
}
