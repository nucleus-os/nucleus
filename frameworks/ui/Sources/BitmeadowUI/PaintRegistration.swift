package import Layers

/// Keep the registered content and its text layouts alive until the
/// transaction or layer has acquired its own reference.
@MainActor
package struct RegisteredPaint {
    let content: PaintContent?

    /// Only a first binding, a clear or a general property edit needs this.
    package var update: Layers.LayerPropertyUpdate {
        Layers.LayerPropertyUpdate(content: content.map(LayerContent.paint) ?? LayerContent.none)
    }
}

/// Lowering and registration for one recorded drawing, independent of the view
/// tree.
///
/// The view publisher and the embedder share the same registration.
/// Each chooses how to bind the result in its own transaction.
package enum PaintRegistration {
    /// Register `recording` at the given authored size and return the update
    /// that binds it. An empty recording produces the clear-content update, so
    /// a view that stops drawing releases its content rather than keeping the
    /// last frame.
    @MainActor
    package static func register(
        _ recording: PaintRecording,
        width: Float,
        height: Float,
        in context: Context,
        textSystem: TextSystem
    ) throws(LayerError) -> RegisteredPaint {
        guard !recording.isEmpty else {
            return RegisteredPaint(content: nil)
        }

        // Resolve recording-local text-layout indices to registry handles. A
        // layout with backing storage vends a stable handle; otherwise a
        // transient one is minted here, never during recording, so recordings
        // stay comparable. The registered content owns them.
        if recording.anchorsText, recording.commands.count == 1,
            recording.textLayouts.count == 1, var command = recording.commands.first,
            command.kind == .textLayout, command.textLayoutHandle == 1,
            command.shading != .effect
        {
            let storage = textSystem.paintingStorage(for: recording.textLayouts[0])
            command.textLayoutHandle = storage?.handle.rawValue ?? 0
            return try RegisteredPaint(
                content: PaintContent.register(
                    [command], payload: recording.payload, width: width, height: height,
                    anchor: recording.anchoring?.anchor, resources: storage.map { [$0] } ?? [],
                    in: context))
        }
        var layouts: [TextLayoutStorage] = []
        var commands = recording.commands
        var effects: [RuntimeEffect] = []
        defer { withExtendedLifetime(effects) {} }
        for i in commands.indices where commands[i].shading == .effect {
            let index = commands[i].effectHandle
            guard index > 0, index <= recording.shaderSources.count else {
                throw LayerError.invalidArgument(detail: "Missing paint shader")
            }
            let effect = try RuntimeEffect.register(
                sksl: recording.shaderSources[Int(index - 1)], in: context)
            commands[i].effectHandle = effect.handle
            effects.append(effect)
        }
        for i in commands.indices where commands[i].kind == .textLayout {
            let index = Int(commands[i].textLayoutHandle)
            guard index > 0, index <= recording.textLayouts.count else {
                commands[i].textLayoutHandle = 0
                continue
            }
            let layout = recording.textLayouts[index - 1]
            guard let storage = textSystem.paintingStorage(for: layout) else {
                commands[i].textLayoutHandle = 0
                continue
            }
            commands[i].textLayoutHandle = storage.handle.rawValue
            layouts.append(storage)
        }

        let content = try PaintContent.register(
            commands,
            payload: recording.payload,
            width: width,
            height: height,
            anchor: recording.anchoring?.anchor,
            resources: layouts,
            in: context)
        return RegisteredPaint(content: content)
    }
}
