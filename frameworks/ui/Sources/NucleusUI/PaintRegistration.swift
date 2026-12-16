package import Layers

/// Registered paint content plus the layer update that binds it.
///
/// Owning: it holds the registered `PaintContent` and any transient text-layout
/// handles alive until it is deallocated. A caller must keep it alive until the
/// update has been appended to a transaction or applied to a layer — releasing
/// early would drop the content's last reference before the compositor reads it.
@MainActor
package final class RegisteredPaint {
    /// The property update binding the registered content, ready to apply.
    package let update: Layers.LayerPropertyUpdate

    private let content: PaintContent?
    private let textLayoutLeases: [TextLayoutLease]

    init(
        update: Layers.LayerPropertyUpdate,
        content: PaintContent?,
        textLayoutLeases: [TextLayoutLease]
    ) {
        self.update = update
        self.content = content
        self.textLayoutLeases = textLayoutLeases
    }

    isolated deinit {
        withExtendedLifetime(textLayoutLeases) {}
        withExtendedLifetime(content) {}
    }
}

/// Lowering and registration for one recorded drawing, independent of the view
/// tree.
///
/// This is the single path from a `PaintRecording` to a `Layers.LayerPropertyUpdate`.
/// `ViewLayerPublisher` calls it from its diff path; the React Native mount
/// path calls the same unit rather than duplicating the lowering, which is what
/// let the parallel committer exist in the first place.
///
/// Host-facing SPI, not product API: a client authoring a `View` subclass sees
/// `GraphicsContext` and never a recording, layer, context, or registrar.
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
            return RegisteredPaint(
                update: Layers.LayerPropertyUpdate(content: LayerContent.none),
                content: nil,
                textLayoutLeases: [])
        }

        // Resolve recording-local text-layout indices to registry handles. A
        // layout with backing storage vends a stable handle; otherwise a
        // transient one is minted here and released when this value dies —
        // never during recording, so recordings stay comparable.
        var leases: [TextLayoutLease] = []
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
            guard let lease = textSystem.makeLayoutLease(for: layout) else {
                commands[i].textLayoutHandle = 0
                continue
            }
            commands[i].textLayoutHandle = lease.handle.rawValue
            leases.append(lease)
        }

        let content = try PaintContent.register(
            commands,
            payload: recording.payload,
            width: width,
            height: height,
            in: context)
        return RegisteredPaint(
            update: Layers.LayerPropertyUpdate(content: .paint(content)),
            content: content,
            textLayoutLeases: leases)
    }
}
