//
// Shell-authored paint (wallpaper tints, status pills, decorations) is published
// as a list of high-level draw commands, not pixels: the producer registers a
// command list and binds the returned handle as a layer's `.paint` content; the
// renderer rasterizes the command list into a texture at frame time. Storing the
// command list (rather than a rasterized image) keeps this store GPU-independent
// — it works in a headless bring-up where no Graphite recorder exists.
// Refcounted: registered at 1, evicted at 0.

package import BitmeadowGraphics
internal import BitmeadowSynchronization

extension PaintCommand {
    /// How near its drawing's far edge a command's has to be, in the command's
    /// own space, to move with it to the last whole pixel.
    package static let edgeTolerance: Float = 1 / 256

    /// Whether it fills a drawing of that size with one opaque color, whatever
    /// pixels the drawing lies on.
    ///
    /// Only what meets the drawing's far edges moves to its last whole pixel.
    /// A rectangle that ends just past them can leave that pixel partly bare,
    /// as can one that is mirrored, turned or no thicker than a point.
    fileprivate func isSolid(over width: Float, _ height: Float) -> Bool {
        guard kind == .rect, !stroke, shading == .color, blurSigma == 0, color.a >= 1, alpha >= 1
        else { return false }
        // A graphics context gives every command a transform, most of them the
        // identity.
        let t = transform ?? PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
        guard t.a > 0, t.d > 0, t.b == 0, t.c == 0 else { return false }
        func covers(
            _ size: Float, from start: Float, _ length: Float, _ factor: Float, _ offset: Float
        ) -> Bool {
            start * factor + offset <= 0 && length * factor > 1
                && abs(start + length - (size - offset) / factor) < Self.edgeTolerance
        }
        return covers(width, from: x, w, t.a, t.tx) && covers(height, from: y, h, t.d, t.ty)
    }
}

// MARK: - Store

/// Refcounted registry of paint command lists keyed by `PaintContentHandle`.
/// The renderer reads `commands(_:)` at frame time. Mirrors `PaintContentStore`.
package final class PaintContentStore: Sendable {
    package struct Content: Sendable {
        package let commands: [PaintCommand]
        private let replay: PaintReplayIndex?

        @MainActor
        func capture(in storage: SnapshotStorage, into keys: inout SnapshotStorage.Links) {
            storage.buffer(commands, restoration: true, into: &keys)
            storage.buffer(payload, restoration: true, into: &keys)
            storage.buffer(imageDependencies, restoration: true, into: &keys)
            replay?.capture(in: storage, into: &keys)
        }

        /// Caller includes the antialias fringe in recording-local points.
        package func commands(intersecting damage: RenderRect) -> [PaintCommand] {
            replay?.select(commands, in: damage) ?? commands
        }
        /// Unique image resources referenced by this immutable command list.
        /// The renderer consumes this directly instead of rescanning commands
        /// every frame to infer cache dependencies.
        package let imageDependencies: [UInt64]
        /// Variable-length data the commands index into via
        /// `payloadOffset`/`payloadLength`. Opaque to this store.
        package let payload: [UInt8]
        package let width: Float
        package let height: Float
        /// Whether a command draws a color beyond sRGB, directly or as a
        /// gradient stop.
        package let needsExtendedRange: Bool
        /// How the drawing is drawn without a texture; nil where it keeps one.
        package private(set) var direct: DirectPainting?
        /// The same drawing for a renderer that draws `pictures` only into
        /// textures: with any of them, the drawing keeps one.
        package func keepingTexture(for pictures: Set<UInt64>) -> Content {
            guard direct != nil, !pictures.isDisjoint(with: imageDependencies)
            else { return self }
            var content = self
            content.direct = nil
            return content
        }
        /// Whether it is few commands, none of which draws a path, blurs, or
        /// reads what lies beneath it. Such a drawing can be drawn along with
        /// others, at no cost to them.
        package let isPlain: Bool
        /// A single text command has no image dependencies. Its layout
        /// and paint handle identify the same ink across frames.
        package let glyphLayout: UInt64?
        /// Where each layer places this ink; nil for a drawing that fills
        /// its layer. Only a single text command has one.
        package let anchor: PaintAnchor?
        package let effectHandles: [UInt64]
        /// Whether a color covers all of it, so that nothing beneath it shows.
        package let isOpaque: Bool
        /// What owns the resources the commands name by handle: whoever holds
        /// the content can draw them.
        private let resources: [any AnyObject & Sendable]

        package init(
            commands: [PaintCommand], payload: [UInt8] = [],
            width: Float, height: Float, anchor: PaintAnchor? = nil,
            resources: [any AnyObject & Sendable] = []
        ) {
            self.resources = resources
            direct = DirectPainting(commands, width: width, height: height)
            isPlain =
                commands.count <= DirectPainting.maximumCommands
                && commands.allSatisfy { command in
                    command.kind != .path && command.kind != .clipPath
                        && command.blend == .srcOver && command.shading != .effect
                        && command.blurSigma == 0
                }
            // Drawing over an opaque color keeps it opaque, where nothing
            // replaces or erases.
            isOpaque =
                commands.prefix { $0.kind != .clipPath }.contains {
                    $0.isSolid(over: width, height)
                } && commands.allSatisfy { $0.blend == .srcOver }
            self.commands = commands
            glyphLayout =
                isPlain && commands.count == 1 && commands[0].kind == .textLayout
                ? commands[0].textLayoutHandle : nil
            self.anchor = glyphLayout == nil ? nil : anchor
            effectHandles = commands.compactMap { $0.effectHandle == 0 ? nil : $0.effectHandle }
            replay = PaintReplayIndex(commands, payload: payload)
            self.imageDependencies = Array(
                Set(
                    commands.compactMap {
                        $0.kind == .image && $0.imageHandle != 0
                            ? $0.imageHandle
                            : nil
                    })
            ).sorted()
            self.payload = payload
            self.width = width
            self.height = height
            self.needsExtendedRange = commands.contains { command in
                command.color.isExtended
                    || (command.payloadLength > 0
                        && PaintPayload.decode(
                            payload, offset: command.payloadOffset, length: command.payloadLength)?
                            .colors.contains(where: \.isExtended) == true)
            }
        }
    }

    /// One immutable description per registration. Sharing this value never
    /// grants a registry reference. Only a pin or a live owner does that.
    package final class Registration: Sendable {
        package let content: Content
        init(_ content: Content) { self.content = content }
    }

    final class Pin: Sendable {
        let registration: Registration
        var content: Content { registration.content }
        private let handle: PaintContentHandle
        private let store: PaintContentStore

        fileprivate init(
            _ store: PaintContentStore, _ handle: PaintContentHandle, _ registration: Registration
        ) {
            self.store = store
            self.handle = handle
            self.registration = registration
        }

        deinit { store.release(handle) }
    }

    func pin(_ handle: PaintContentHandle) -> Pin? {
        state.withLock {
            guard let registration = $0.entries[handle]?.registration else { return nil }
            $0.entries[handle]!.refs += 1
            return Pin(self, handle, registration)
        }
    }

    private struct Entry {
        let registration: Registration
        var refs: UInt32
    }

    private struct State {
        var entries: [PaintContentHandle: Entry] = [:]
        var nextHandle: UInt64 = 1
    }

    private let state = Lock(State())

    private let effects: RuntimeEffectStore

    package init(effects: RuntimeEffectStore = RuntimeEffectStore()) {
        self.effects = effects
    }

    package var count: Int {
        state.withLock { $0.entries.count }
    }

    /// Register a command list at refcount 1 and return its handle. Mirrors
    /// `registerCommands`.
    @discardableResult
    package func register(
        _ commands: [PaintCommand], payload: [UInt8] = [],
        width: Float, height: Float, anchor: PaintAnchor? = nil,
        resources: [any AnyObject & Sendable] = []
    ) -> PaintContentHandle {
        for command in commands where command.shading == .effect {
            effects.retain(command.effectHandle)
        }
        let registration = Registration(
            Content(
                commands: commands, payload: payload, width: width,
                height: height, anchor: anchor, resources: resources))
        return state.withLock {
            let handle = PaintContentHandle(raw: $0.nextHandle)
            $0.nextHandle &+= 1
            if $0.nextHandle == 0 { $0.nextHandle = 1 }
            $0.entries[handle] = Entry(registration: registration, refs: 1)
            return handle
        }
    }

    /// Add one ref. No-op for an unknown handle. Mirrors `retain`.
    package func retain(_ handle: PaintContentHandle) {
        state.withLock {
            guard $0.entries[handle] != nil else { return }
            $0.entries[handle]!.refs &+= 1
        }
    }

    /// Drop one ref; evict at zero. No-op for an unknown handle. Mirrors
    /// `release` (image-handle release inside a command is the renderer's image
    /// registry's concern — this store holds only the command list).
    package func release(_ handle: PaintContentHandle) {
        state.withLock {
            guard var entry = $0.entries[handle] else { return }
            if entry.refs > 1 {
                entry.refs -= 1
                $0.entries[handle] = entry
            } else {
                $0.entries[handle] = nil
                for command in entry.registration.content.commands where command.shading == .effect
                {
                    effects.release(command.effectHandle)
                }
            }
        }
    }

    /// The command list registered for `handle`, or nil if unknown. Mirrors
    /// `displayList`/`picture` queries.
    package func commands(_ handle: PaintContentHandle) -> [PaintCommand]? {
        registration(handle)?.content.commands
    }

    package func content(_ handle: PaintContentHandle) -> Content? {
        registration(handle)?.content
    }

    package func registration(_ handle: PaintContentHandle) -> Registration? {
        state.withLock { $0.entries[handle]?.registration }
    }
}
