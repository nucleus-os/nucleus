internal import NucleusGraphics
import NucleusSkiaGraphiteBridge

// C++ owns both values until this call returns. Never suspend or retain a pointer.
@c(paintGroup)
public func paintGroup(
    _ target: UnsafeRawPointer, _ texture: UnsafeRawPointer, _ group: Int32
) {
    let canvas = unsafe target.assumingMemoryBound(to: nucleus.skia.Canvas.self).pointee
    let image = unsafe texture.assumingMemoryBound(to: nucleus.skia.Image.self).pointee
    var payload: [UInt8] = []
    let white = Color(r: 1, g: 1, b: 1, a: 1)
    let commands: [PaintCommand]
    switch group {
    case 0:
        let gradient = PaintPayload.append(
            to: &payload, verbs: [.move, .quad, .line, .close],
            points: [5, 60, 25, -30, 118, 42, 45, 60],
            scalars: [8, 8, 96, 48], colors: [white, Color(r: 0, g: 0, b: 1, a: 1)])!
        commands = [
            PaintCommand(
                kind: .path, shading: .linearGradient,
                payloadOffset: gradient.offset, payloadLength: gradient.length, antialias: true),
            PaintCommand(
                kind: .roundedRect, blend: .multiply, w: 44, h: 44, radius: 22,
                color: Color(r: 0, g: 1, b: 1, a: 1), antialias: true,
                transform: PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 14, ty: 16)),
        ]
    case 1:
        commands = [PaintCommand(kind: .image, w: 40, h: 28, imageHandle: 9)]
    default:
        let rect = PaintPayload.append(
            to: &payload, verbs: [.move, .line, .line, .line, .close],
            points: [96, 64, 116, 64, 116, 84, 96, 84], scalars: [], colors: [])!
        commands = [
            PaintCommand(
                kind: .path, shading: .effect, effectHandle: 7,
                payloadOffset: rect.offset, payloadLength: rect.length)
        ]
    }
    unsafe PaintRasterizer.draw(
        commands: commands, payload: payload, onto: canvas, scaleX: 1, scaleY: 1,
        resolveImage: { $0 == 9 ? image : nil },
        resolveEffect: { id in
            guard id == 7 else { return nil }
            let source = Array("half4 main(float2 p) { return half4(0, 1, 0, 1); }".utf8)
            return nucleus.skia.makeRuntimeEffect(source.span)
        })
}
