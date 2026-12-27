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
        guard output.x == 0, output.y == 0,
            let area = (composition.repair ?? Region(output)).bounds
        else { return nil }
        self.area = area
        func integral(_ r: PlanRect) -> RegionRect? {
            guard r.x.rounded() == r.x, r.y.rounded() == r.y,
                r.w.rounded() == r.w, r.h.rounded() == r.h
            else { return nil }
            return r.wholePixels
        }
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
            case .draw(let items):
                for item in items {
                    guard !item.inPlace else { return nil }
                    let clip = item.clip ?? composition.repair ?? Region(composition.output)
                    let source: PlanTextureReference
                    let src, dst: PlanRect
                    let alpha: Float
                    let blend: FramePlanning.BlendMode
                    switch plan.ops[item.operation] {
                    case .fillQuad(let q):
                        guard q.maskRRect == nil, let box = integral(q.dst) else { return nil }
                        for rect in clip.rectangles {
                            if let part = box.intersection(rect) {
                                solid(q.color, q.blendMode, part)
                            }
                        }
                        continue
                    case .textureQuad(let q):
                        guard q.role == .content, let handle = q.texture,
                            q.maskRRect == nil, q.transform == .none,
                            q.foregroundVibrancy == nil, q.unclippedPaintDestination == nil
                        else { return nil }
                        source = .init(role: q.role, handle: handle)
                        (src, dst, alpha, blend) = (q.src, q.dst, q.alpha, q.blendMode)
                    case .shadowQuad(let q):
                        guard let handle = q.texture, q.material == nil else { return nil }
                        source = .init(role: .shadow, handle: handle)
                        (src, dst, alpha, blend) = (q.src, q.dst, q.alpha, .srcOver)
                    case .visualStyle, .backdrop:
                        return nil
                    }
                    guard let input = integral(src), let box = integral(dst),
                        input.width == box.width, input.height == box.height,
                        sources[source]?.intersection(input) == input
                    else { return nil }
                    // Keep the original origin through occlusion and repair clipping.
                    let dx = Int64(input.x) - Int64(box.x)
                    let dy = Int64(input.y) - Int64(box.y)
                    guard let x = Int32(exactly: dx), let y = Int32(exactly: dy) else { return nil }
                    for rect in clip.rectangles {
                        guard let part = box.intersection(rect) else { continue }
                        append(
                            part, blend, SIMD4(repeating: alpha), source: source,
                            offset: SIMD2(x, y))
                    }
                }
            }
        }
        clear = start
        instances = data
        batches = runs
    }
}
