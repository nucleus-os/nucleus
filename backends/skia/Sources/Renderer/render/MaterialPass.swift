internal import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
import SkiaGraphiteBridge

/// Draws the materials of frames: what lies beneath one goes down through
/// halved sizes and back up, and the last step gives it its look.
/// `FrameDraws` says what each step draws, for this and for the composers.
///
/// Owned by the frame driver, on its recorder. It keeps the images of the
/// smaller sizes from frame to frame.
@safe final class MaterialPass {
    private struct Size {
        let level: Int
        let range: ContentRange
        let width: Int32
        let height: Int32
    }

    private let recorder: nucleus.skia.Recorder
    private let storage: ImageStorage
    private let descend: nucleus.skia.RuntimeEffect
    private let ascend: nucleus.skia.RuntimeEffect
    private let glass: nucleus.skia.RuntimeEffect
    private let noise: FinalPass.Table
    /// Every material of a recording goes through the same ones: it is done
    /// with them before the next one begins.
    private var levels = unsafe KeptImages<Size, nucleus.skia.Surface>()

    /// Nil when the GPU cannot make the programs or the threshold map.
    init?(recorder: nucleus.skia.Recorder, storage: ImageStorage) {
        unsafe self.recorder = recorder
        self.storage = storage
        func effect(_ main: String) -> nucleus.skia.RuntimeEffect? {
            let source = Array((Self.steps + main).utf8)
            let effect = nucleus.skia.makeRuntimeEffect(source.span)
            return effect.isValid() ? effect : nil
        }
        guard let descend = effect(Self.descent), let ascend = effect(Self.ascent),
            let glass = effect(Self.look),
            let noise = unsafe FinalPass.table(recorder, storage, .noise)
        else { return nil }
        self.descend = descend
        self.ascend = ascend
        self.glass = glass
        self.noise = noise
    }

    /// Have room for `levels`, those of a frame. False when there is none, and
    /// its materials cannot be drawn.
    func prepare(_ levels: [FrameGraph.Level]) -> Bool {
        levels.allSatisfy { level in
            guard case .level(let index, beneath: _)? = level.resources.first else { return false }
            let bounds = level.storage.bounds
            return unsafe image(
                .init(
                    level: index, range: level.storage.range ?? .standard, width: bounds.width,
                    height: bounds.height)) != nil
        }
    }

    /// Draw `spec` onto what `surface` holds, whose first pixel is the output's.
    /// False when it could not be.
    func draw(
        _ spec: ExecSpec, _ pyramid: DualKawase.Pyramid, onto surface: nucleus.skia.Surface
    ) -> Bool {
        let scene = unsafe surface.imageView()
        guard unsafe scene.isValid() else { return false }
        let range: ContentRange = unsafe scene.isExtendedRange() ? .extended : .standard
        var images: [nucleus.skia.Surface] = unsafe []
        for level in 1..<pyramid.grids.count {
            let held = pyramid.held(at: level)
            guard
                let image = unsafe image(
                    .init(level: level, range: range, width: held.width, height: held.height))
            else { return false }
            unsafe images.append(image)
        }
        for step in pyramid.steps.dropLast() {
            let target = unsafe images[step.to - 1]
            let source = unsafe step.from == 0 ? scene : images[step.from - 1].imageView()
            let quad = FrameDraws.blur(
                taking: step, of: pyramid,
                from: step.from == 0 ? pyramid.grids[0] : pyramid.held(at: step.from),
                into: pyramid.held(at: step.to))
            let shader = unsafe (step.isDescent ? descend : ascend).makeShaderWithImage(
                Self.uniforms(quad).span, source)
            guard unsafe fill(quad.area, with: shader, blend: .src, onto: target)
            else { return false }
        }
        let quad = FrameDraws.glass(spec, of: pyramid, in: range)
        var children = nucleus.skia.RuntimeChildren()
        unsafe children.addImage(images[0].imageView(), true, false)
        unsafe children.addImage(noise.image, false, true)
        noise.hold.read()
        let shader = unsafe glass.makeShaderWithChildren(
            (Self.uniforms(quad) + Self.look(quad)).span, children)
        return unsafe fill(quad.area, with: shader, blend: .srcOver, onto: surface)
    }

    /// The recording being made was submitted.
    func settle() { unsafe levels.settle(submitted: true, isShort: storage.isShort) }

    /// An image at least as large as `size`. It is made larger than that, so
    /// that a material that grows keeps the one it has for a while.
    private func image(_ size: Size) -> nucleus.skia.Surface? {
        let kept = unsafe levels.use { known, _, _ in
            known.level == size.level && known.range == size.range && known.width >= size.width
                && known.height >= size.height
        }
        if let kept = unsafe kept { return unsafe kept }
        let longest = unsafe recorder.maxTextureSize()
        func rounded(_ length: Int32) -> Int32 {
            max(length, min((length + 255) & ~255, longest))
        }
        let size = Size(
            level: size.level, range: size.range, width: rounded(size.width),
            height: rounded(size.height))
        let made = unsafe storage.make(
            .scratch,
            bytes: CompositionFormat(width: size.width, height: size.height, range: size.range)
                .bytes, need: .required
        ) { unsafe recorder.surface(width: size.width, height: size.height, range: size.range) }
        guard let (surface, lease) = unsafe made.image else { return nil }
        unsafe levels.add(surface, for: size, ImageStorage.Hold(lease, in: storage))
        return unsafe surface
    }

    private func fill(
        _ area: SIMD4<Float>, with shader: nucleus.skia.Shader, blend: nucleus.skia.BlendMode,
        onto surface: nucleus.skia.Surface
    ) -> Bool {
        let canvas = unsafe surface.getCanvas()
        guard unsafe shader.isValid(), unsafe canvas.isValid() else { return false }
        var paint = nucleus.skia.Paint()
        paint.alpha = 1
        paint.blend = blend
        unsafe canvas.drawShaderRect(
            nucleus.skia.RectF(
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
