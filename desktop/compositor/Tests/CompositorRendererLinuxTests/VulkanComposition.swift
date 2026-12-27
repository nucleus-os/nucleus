import RenderModel

@testable import FramePlanning

/// Lower only what the comparison can reproduce exactly. An unsupported
/// operation rejects the whole recording before touching a command buffer.
struct VulkanComposition {
    struct Instance {
        let bounds: SIMD4<Float>
        let modulation: SIMD4<Float>
        let sampling: SIMD4<Int32>
    }

    struct Batch {
        let first: UInt32
        var count: UInt32
        let blend: FramePlanning.BlendMode
        var texture: PlanTextureReference?
    }

    let area: RegionRect
    let clear: Float4?
    let instances: [Instance]
    let batches: [Batch]

    init?(
        _ composition: FrameComposition, of plan: FramePlan,
        background: Float4, sources: [PlanTextureReference: RegionRect]
    ) {
        let output = composition.output
        guard output.x == 0, output.y == 0, let area = composition.area.bounds else { return nil }
        self.area = area
        let sx = 2 / Float(output.width)
        let sy = 2 / Float(output.height)
        var start: Float4?
        var data = [Instance]()
        var runs = [Batch]()
        func append(
            _ r: RegionRect, _ blend: FramePlanning.BlendMode, _ color: SIMD4<Float>,
            source: PlanTextureReference? = nil, offset: SIMD2<Int32> = .zero
        ) {
            // A solid can share any binding. A later texture may claim a
            // solid-only run. Never reorder even when a texture repeats.
            if let last = runs.last, last.blend == blend,
                last.texture == nil || source == nil || last.texture == source
            {
                runs[runs.count - 1].texture = last.texture ?? source
                runs[runs.count - 1].count += 1
            } else {
                runs.append(
                    Batch(first: UInt32(data.count), count: 1, blend: blend, texture: source))
            }
            let bounds = SIMD4(
                Float(r.x) * sx - 1, Float(r.y) * sy - 1,
                Float(r.x + r.width) * sx - 1, Float(r.y + r.height) * sy - 1)
            data.append(
                Instance(
                    bounds: bounds, modulation: color,
                    sampling: SIMD4(offset.x, offset.y, source == nil ? 0 : 1, 0)))
        }
        func solid(_ color: Float4, _ blend: FramePlanning.BlendMode, _ rect: RegionRect) {
            let (r, g, b, a) = color
            // A clear covers the complete render area, including holes.
            // A disconnected repair therefore keeps the original load.
            if data.isEmpty, start == nil, rect == area, blend == .src || a == 1 {
                start = (r * a, g * a, b * a, a)
            } else {
                append(rect, a == 1 ? .srcOver : blend, SIMD4(r * a, g * a, b * a, a))
            }
        }
        for pass in composition.passes {
            switch pass {
            case .clear(let region):
                for rect in region.rectangles { solid(background, .src, rect) }
            case .restore, .backdrop:
                return nil
            case .draw(let pieces):
                for piece in pieces {
                    guard !piece.inPlace, piece.texel == nil else { return nil }
                    let source: PlanTextureReference
                    let mapping: SourceMapping
                    let alpha: Float
                    let blend: FramePlanning.BlendMode
                    switch plan.ops[piece.operation] {
                    case .fillQuad(let q):
                        guard q.maskRRect == nil, q.dst.exactPixels != nil else { return nil }
                        solid(q.color, q.blendMode, piece.area)
                        continue
                    case .textureQuad(let q):
                        guard q.role == .content, let handle = q.texture,
                            q.maskRRect == nil, q.foregroundVibrancy == nil,
                            q.unclippedPaintDestination == nil
                        else { return nil }
                        source = .init(role: q.role, handle: handle)
                        (mapping, alpha, blend) = (q.mapping, q.alpha, q.blendMode)
                    case .shadowQuad(let q):
                        guard let handle = q.texture, q.material == nil else { return nil }
                        source = .init(role: .shadow, handle: handle)
                        (mapping, alpha, blend) = (q.mapping, q.alpha, .srcOver)
                    case .visualStyle, .backdrop:
                        return nil
                    }
                    guard let offset = mapping.translation, let input = mapping.source?.exactPixels,
                        sources[source]?.intersection(input) == input
                    else { return nil }
                    append(
                        piece.area, blend, SIMD4(repeating: alpha), source: source,
                        offset: SIMD2(offset.x, offset.y))
                }
            }
        }
        clear = start
        instances = data
        batches = runs
    }
}
