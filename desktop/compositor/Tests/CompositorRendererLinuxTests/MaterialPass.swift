import FrameExecution
import BitmeadowGraphics
import RenderModel
import SkiaGraphiteBridge

/// The steps that `FrameDraws` gives for a material, as programs of Skia's:
/// what lies beneath goes down through halved sizes and back up to the half
/// size, from which the last step gives the material its look.
///
/// Every material of a recording goes through the same images, and is done with
/// them before the next one begins. So is a recording before the next.
@safe final class MaterialPass {
    private struct Size: Hashable {
        /// How often the scene was halved; 0 for the half size that they end in.
        let level: Int
        let range: ContentRange
        let width: Int32
        let height: Int32
    }

    private let recorder: bitmeadow.skia.Recorder
    private let descend: bitmeadow.skia.RuntimeEffect
    private let ascend: bitmeadow.skia.RuntimeEffect
    private let glass: bitmeadow.skia.RuntimeEffect
    private let noise: bitmeadow.skia.Image
    private var images: [Size: bitmeadow.skia.Surface] = unsafe [:]

    /// Nil when Skia cannot make the programs.
    init?(recorder: bitmeadow.skia.Recorder) {
        unsafe self.recorder = recorder
        func effect(_ main: String) -> bitmeadow.skia.RuntimeEffect? {
            let source = Array((Self.steps + main).utf8)
            let effect = bitmeadow.skia.makeRuntimeEffect(source.span)
            return effect.isValid() ? effect : nil
        }
        guard let descend = effect(Self.descent), let ascend = effect(Self.ascent),
            let glass = effect(Self.look)
        else { return nil }
        self.descend = descend
        self.ascend = ascend
        self.glass = glass
        unsafe noise = FinalPass.image(of: .noise, on: recorder)
    }

    private func half(of output: RegionRect, _ range: ContentRange) -> bitmeadow.skia.Surface {
        let half = DualKawase.halfSize(of: output)
        return unsafe image(.init(level: 0, range: range, width: half.width, height: half.height))
    }

    /// Take the steps of `pyramid` from what `surface` holds, whose first pixel
    /// is that of `output`, into the half size. False when they could not be
    /// drawn.
    func filter(
        _ surface: bitmeadow.skia.Surface, by pyramid: DualKawase.Pyramid, of output: RegionRect
    ) -> Bool {
        let scene = unsafe surface.imageView()
        guard unsafe scene.isValid() else { return false }
        let range: ContentRange = unsafe scene.isExtendedRange() ? .extended : .standard
        /// The last image drawn into, and the pixels of its size it holds.
        var source = unsafe scene
        var held = pyramid.grids[0]
        for (index, step) in pyramid.steps.enumerated() {
            var target = unsafe half(of: output, range)
            var bounds = pyramid.grids[1]
            if index < pyramid.steps.count - 1 {
                guard let scratch = pyramid.scratch(at: step.to) else { return false }
                unsafe target = image(
                    .init(
                        level: step.to, range: range, width: scratch.width,
                        height: scratch.height))
                bounds = scratch
            }
            let quad = FrameDraws.blur(taking: step, of: pyramid, from: held, into: bounds)
            let shader = unsafe (step.isDescent ? descend : ascend).makeShaderWithImage(
                Self.uniforms(quad).span, source)
            guard unsafe fill(quad.area, with: shader, blend: .src, onto: target)
            else { return false }
            unsafe source = target.imageView()
            held = bounds
        }
        return true
    }

    /// Draw `spec`, which takes `backdrop`, onto what `surface` holds, whose
    /// first pixel is the output's. It shows what was filtered last. False when
    /// it could not be drawn.
    func draw(
        _ spec: ExecSpec, as backdrop: FrameComposition.Backdrop,
        onto surface: bitmeadow.skia.Surface
    ) -> Bool {
        let scene = unsafe surface.imageView()
        guard unsafe scene.isValid() else { return false }
        let range: ContentRange = unsafe scene.isExtendedRange() ? .extended : .standard
        guard let glassQuad = FrameDraws.glass(spec, as: backdrop, in: range) else { return false }
        var children = bitmeadow.skia.RuntimeChildren()
        unsafe children.addImage(half(of: backdrop.output, range).imageView(), true, false)
        unsafe children.addImage(noise, false, true)
        let shader = unsafe glass.makeShaderWithChildren(
            (Self.uniforms(glassQuad) + Self.look(glassQuad)).span, children)
        let replaced = backdrop.replaces
        return replaced.rectangles.allSatisfy {
            unsafe fill(FrameDraws.edges($0), with: shader, blend: .src, onto: surface)
        }
            && backdrop.draws.subtracting(replaced).rectangles.allSatisfy {
                unsafe fill(FrameDraws.edges($0), with: shader, blend: .srcOver, onto: surface)
            }
    }

    private func image(_ size: Size) -> bitmeadow.skia.Surface {
        if let image = unsafe images[size] { return unsafe image }
        let image = unsafe recorder.makeOffscreenSurface(
            size.width, size.height, size.range == .extended ? .extended : .standard)
        unsafe images[size] = unsafe image
        return unsafe image
    }

    private func fill(
        _ area: SIMD4<Float>, with shader: bitmeadow.skia.Shader, blend: bitmeadow.skia.BlendMode,
        onto surface: bitmeadow.skia.Surface
    ) -> Bool {
        let canvas = unsafe surface.getCanvas()
        guard unsafe shader.isValid(), unsafe canvas.isValid() else { return false }
        var paint = bitmeadow.skia.Paint()
        paint.alpha = 1
        paint.blend = blend
        unsafe canvas.drawShaderRect(
            bitmeadow.skia.RectF(
                x: area.x, y: area.y, width: area.z - area.x, height: area.w - area.y),
            shader, paint)
        return true
    }

    private static func values(_ vectors: SIMD4<Float>...) -> [Float] {
        vectors.flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }

    private static func uniforms(_ quad: FrameDraws.Quad) -> [Float] {
        values(quad.edges, quad.texels, quad.column, quad.row)
    }

    private static func look(_ quad: FrameDraws.Quad) -> [Float] {
        values(quad.color, quad.mask, quad.radii) + [quad.features.contains(.limited) ? 1 : 0]
    }

    // MARK: - Programs

    /// What every step begins with. Its uniforms are those of a record.
    private static let steps = """
        uniform shader image;
        uniform float4 edges;
        uniform float4 texels;
        uniform float4 column;
        uniform float4 row;

        float4 spot(float2 at) {
            return float4(image.eval(clamp(at, texels.xy, texels.zw)));
        }
        float2 texel(float2 p) {
            return float2(dot(column.xyz, float3(p, 1)), dot(row.xyz, float3(p, 1)));
        }
        float4 diagonals(float2 at) {
            float2 down = edges.xy;
            float2 up = float2(down.x, -down.y);
            return spot(at - down) + spot(at + down) + spot(at - up) + spot(at + up);
        }
        float4 descended(float2 p) {
            float2 at = texel(p);
            return (4 * spot(at) + diagonals(at)) / 8;
        }
        float4 ascended(float2 p) {
            float2 at = texel(p);
            float2 across = float2(2 * edges.x, 0);
            float2 down = float2(0, 2 * edges.y);
            float4 straight = spot(at - across) + spot(at + across) + spot(at - down)
                + spot(at + down);
            return (straight + 2 * diagonals(at)) / 12;
        }

        """

    private static let descent = "half4 main(float2 p) { return half4(descended(p)); }"
    private static let ascent = "half4 main(float2 p) { return half4(ascended(p)); }"

    /// The last step. The tint is premultiplied.
    private static let look = """
        uniform shader noise;
        uniform float4 tint;
        uniform float4 mask;
        uniform float4 radii;
        uniform float limited;

        float arc(float2 beyond, float radius, float sides) {
            float2 at = beyond + radius;
            return min(at.x, at.y) > 0 ? length(at) - radius : sides;
        }
        float coverage(float2 p) {
            float4 beyond = float4(mask.xy - p, p - mask.zw);
            float sides = max(max(beyond.x, beyond.y), max(beyond.z, beyond.w));
            float top = max(arc(beyond.xy, radii.x, sides), arc(beyond.zy, radii.y, sides));
            float bottom = max(arc(beyond.zw, radii.z, sides), arc(beyond.xw, radii.w, sides));
            return saturate(0.5 - max(sides, max(top, bottom)));
        }
        half4 main(float2 p) {
            float4 color = ascended(p);
            float light = dot(color.rgb, float3(0.213, 0.715, 0.072));
            color.rgb = light + (color.rgb - light) * edges.z;
            color.rgb += (float(noise.eval(p).r) - 0.5) * row.w * color.a;
            if (limited > 0.5) { color.rgb = clamp(color.rgb, float3(0), float3(color.a)); }
            color = tint + color * (1 - tint.a);
            return half4(color * (edges.w * coverage(p)));
        }
        """
}
