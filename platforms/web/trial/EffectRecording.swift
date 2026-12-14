// Appended to the trial copy of GraphicsContext on both targets. The public
// Shading catalog stops at gradients. Use the existing retained effect payload.
extension GraphicsContext {
    package func fill(_ path: Path, effect: RuntimeEffect, uniforms: [Float]) {
        var command = PaintCommand(
            kind: .path, flags: pathFlags(path, stroke: false),
            shading: .effect, effectHandle: effect.handle)
        applyStyle(&command, color: Color(1, 1, 1, 1))
        guard applyCurrentTransform(to: &command), let points = narrow(path.points),
            let slice = PaintPayload.append(
                to: &storedRecording.payload, verbs: path.verbs,
                points: points, scalars: uniforms)
        else { return }
        command.payloadOffset = slice.offset
        command.payloadLength = slice.length
        append(command)
    }
}
