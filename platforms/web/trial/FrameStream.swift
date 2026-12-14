import NucleusFramePlanning
import NucleusGraphics
import NucleusRenderModel
import NucleusTextMetrics
import TrialDraw

// The borrowed canvas stays inside one synchronous Wasm call. Reject
// additions to the portable workload until the reference can verify them.
@c(recordStream)
public func recordStream(_ stream: UnsafeMutableRawPointer, _ canvas: UnsafeMutableRawPointer) {
    let frame = prepare(scene())
    let (content, line, origins) = recordedPaint()
    let paint = frame.resourceSummary.paintRequests[0].production(content: content, scale: 2)
    var order: [UInt64] = []
    for op in frame.ops {
        guard case .textureQuad(let quad) = op, quad.texture?.raw == 7,
            quad.alpha == 1, quad.blendMode == .srcOver
        else { preconditionFailure("Unexpected frame operation") }
        let dst = quad.dst
        order.append(quad.layerId)
        if quad.role == .content {
            clientQuad(canvas, dst.x, dst.y, dst.w, dst.h)
            continue
        }
        precondition(quad.role == .paint && quad.layerId == paint.layerID)
        precondition(paint.content.needsExtendedRange && paint.width == 16 && paint.height == 12)
        let backing = beginBacking(stream, dst.x, dst.y, dst.w, dst.h)!
        for command in paint.content.commands {
            switch (command.kind, command.blend, command.sample) {
            case (.image, .src, .image(9)):
                imageCommand(backing, command.w, command.h, 0)
            case (.image, .dstIn, .coverage(9)):
                imageCommand(backing, command.w, command.h, 1)
            case (.rect, .multiply, nil):
                multiplyCommand(backing, command.w, command.h, command.color.r)
            case (.textLayout, .srcOver, .text(let handle)):
                let offsets = origins[handle]!
                precondition(offsets.count == line.text.unicodeScalars.count)
                for (scalar, offset) in zip(line.text.unicodeScalars, offsets) {
                    glyphCommand(
                        backing, scalar.value, command.x + Float(offset),
                        command.y + Float(line.baselineY))
                }
            default: preconditionFailure("Unexpected paint operation")
            }
        }
        endBacking(stream)
    }
    precondition(order == [1, 2, 3])
}
