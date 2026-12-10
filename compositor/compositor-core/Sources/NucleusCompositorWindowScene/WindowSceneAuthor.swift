package import NucleusLayers
import NucleusRenderHost

internal import NucleusTypes

/// Failure type for the scene author's rich-throwing entry points. One case: the
/// caller maps any thrown layer/transaction error to this single tag.
package enum HostCallError: Error {
    case failed
}

/// Per-edge chrome reservation around a window's content, mirroring
/// `NSEdgeInsets` (top, left, bottom, right ordering). The scene author insets
/// the content viewport (and the scaled backing) by these within the presented
/// outer frame, leaving the band for compositor-drawn chrome. All zero for
/// undecorated and fullscreen windows.
package struct WindowEdgeInsets: Sendable, Equatable {
    package var top: Double
    package var left: Double
    package var bottom: Double
    package var right: Double

    package init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    package static let zero = WindowEdgeInsets()
}

/// A spring that window geometry follows to a new layout.
package struct WindowSpring: Sendable, Equatable {
    package var mass: Float
    package var stiffness: Float
    package var damping: Float

    package init(mass: Float, stiffness: Float, damping: Float) {
        self.mass = mass
        self.stiffness = stiffness
        self.damping = damping
    }
}

/// How a layout change reaches the window's layers.
package enum WindowLayoutTransition: Sendable, Equatable {
    /// Set the model. A frame motion in flight keeps running to its end, as a
    /// Core Animation animation outlives a later model change.
    case model
    /// Set the model and end any frame motion in flight: the layers show the
    /// new layout at once.
    case immediate
    /// Ease every geometric change with `spring`. A motion in flight is
    /// replaced, and the new one continues from what it presented.
    case spring(WindowSpring)
}

/// Reads the value a layer shows on screen, its animations included: the
/// renderer's retained store answers for the compositor.
package typealias PresentedLayerValue =
    @MainActor (
        _ layerID: UInt64, _ keyPath: LayerAnimationKeyPath
    ) -> Double?

/// The window geometry derived from one layout: the layers a window motion
/// moves, as affine functions of the outer frame, so springs with one set of
/// parameters keep them consistent at every instant.
private struct WindowSceneGeometry: Equatable {
    var frame: GeometryRect
    var contentViewport: GeometryRect

    init(frame: GeometryRect, chromeInsets: WindowEdgeInsets) {
        self.frame = frame
        contentViewport = GeometryRect(
            x: chromeInsets.left,
            y: chromeInsets.top,
            width: max(1.0, frame.width - chromeInsets.left - chromeInsets.right),
            height: max(1.0, frame.height - chromeInsets.top - chromeInsets.bottom)
        )
    }

    /// The per-axis scale that maps `reference` onto this content viewport.
    func contentScale(from reference: GeometrySize) -> GeometryPoint {
        GeometryPoint(
            x: contentViewport.width / max(1.0, reference.width),
            y: contentViewport.height / max(1.0, reference.height))
    }
}

/// Where a tile's snapshot was taken: the buffer rect it shows and the content
/// viewport that buffer filled. The overlay scales with the content viewport
/// from there, so it starts on the pixels it replaced exactly.
private struct SnapshotCapture: Equatable {
    var backing: GeometryRect
    var viewport: GeometrySize
}

/// What the author last did to one window's motion.
private struct WindowMotionState {
    /// The geometry of the last authored layout: where a new motion starts when
    /// none is in flight.
    var geometry: WindowSceneGeometry?
    /// The capture of the snapshot overlay, while one exists.
    var snapshot: SnapshotCapture?
    /// Whether the snapshot overlay is dissolving into the live content.
    var snapshotDissolving = false
    /// The frame motion in flight, by generation; a superseded motion's
    /// completion is ignored.
    var motionGeneration: UInt64 = 0
    var motionInFlight = false
    /// Everything the window's layers cover while its frame motion runs: the
    /// frames of every motion it continued from, and its target.
    var extent: GeometryRect?
    /// Open, minimize, restore, and dissolve effects in flight.
    var effectsInFlight = 0
    /// The snapshot overlay changed since the last authored layout, which
    /// must place it even when the layout itself is unchanged.
    var overlayStale = false
}

private struct AuthoredWindowLayout: Equatable {
    let frame: GeometryRect
    let backingFrame: GeometryRect?
    let chromeInsets: WindowEdgeInsets
    let chromeFocused: Bool
}

extension GeometryRect {
    /// The smallest rect containing both.
    fileprivate func union(_ other: GeometryRect) -> GeometryRect {
        let minX = min(x, other.x)
        let minY = min(y, other.y)
        return GeometryRect(
            x: minX, y: minY,
            width: max(x + width, other.x + other.width) - minX,
            height: max(y + height, other.y + other.height) - minY)
    }
}

@MainActor
package final class WindowSceneAuthor {
    package typealias CommitSinkFactory = @MainActor () throws(LayerError) -> any CommitSink

    private static let windowCornerRadius: Float = 10

    private let commitSinkFactory: CommitSinkFactory
    private let presentedValue: PresentedLayerValue?
    /// Keys for departing scenes, outside the surface id space.
    private var nextDepartingKey: UInt64 = 1 << 63
    private var contexts: [UInt64: Context] = [:]
    private var contextsByID: [UInt32: Context] = [:]
    private var scenes: [UInt64: WindowScene] = [:]

    // Compositor-root ownership — the scene feeder's self-hosting path, and the live
    // scene authority. The author owns the `.compositor` context, the root container every
    // window hosts beneath, and — per surface — the `RemoteHostLayer` (kind `.host`,
    // pointing at the surface's own context) plus its z-orderable container. The feeder
    // drives this through the self-allocating `surfaceAttached(surfaceID:frame:)` and
    // `setWindowOrder`.
    private var rootContext: Context?
    private var compositorRoot: LayerID = LayerID(rawValue: 0)
    private var hostingBySurface: [UInt64: (host: LayerID, container: LayerID)] = [:]
    private var lastWindowOrder: [UInt64]?
    private var authoredLayouts: [UInt64: AuthoredWindowLayout] = [:]
    private var motionStates: [UInt64: WindowMotionState] = [:]

    // Child surfaces (subsurfaces, popups) share their parent window's context: a
    // single backing layer parented under the parent's content (subsurface) or
    // popup (popup) layer. They register a lightweight `scenes` entry so the content
    // publish (`setContent`/`setBackgroundEffect`) resolves their backing layer, but
    // are tracked here so teardown removes only the child's own layer and never the
    // parent window's root/content/popup tree.
    private var childSurfaces: Set<UInt64> = []

    /// Layer transactions update the local model eagerly even when a commit sink
    /// rejects the encoded transaction. Destructive author operations therefore
    /// snapshot and restore their local topology on failure so a retry emits the
    /// same removal instead of silently accepting an empty mutation.
    private struct LocalLayerTopology {
        let id: LayerID
        let descriptor: LayerDescriptor
        let parentID: LayerID?
        let index: UInt32
    }

    /// - Parameters:
    ///   - commitSinkFactory: Makes the commit sink each context publishes to.
    ///   - presentedValue: Reads what a layer shows on screen, so a motion can
    ///     stop at its presented values. Without one, a stopped motion shows
    ///     its model.
    package init(
        commitSinkFactory: @escaping CommitSinkFactory,
        presentedValue: PresentedLayerValue? = nil
    ) {
        self.commitSinkFactory = commitSinkFactory
        self.presentedValue = presentedValue
    }

    private func captureTopology(
        in context: Context,
        layerIDs: Set<LayerID>
    ) -> [LocalLayerTopology] {
        layerIDs.compactMap { id in
            guard let layer = context.layers[id] else { return nil }
            let index =
                layer.parent?.sublayers.firstIndex {
                    $0 === layer
                }.map(UInt32.init) ?? UInt32.max
            return LocalLayerTopology(
                id: id,
                descriptor: layer.descriptor,
                parentID: layer.parent?.id,
                index: index)
        }
    }

    private func restoreTopology(
        _ topology: [LocalLayerTopology],
        in context: Context,
        removing createdIDs: Set<LayerID> = []
    ) {
        var rollback = LayerTransaction(context: context)
        for id in createdIDs {
            if let layer = context.layers[id] {
                try? rollback.remove(layer)
            }
        }
        for item in topology where context.layers[item.id] == nil {
            _ = rollback.createLayer(
                id: item.id,
                item.descriptor)
        }
        let byID = Dictionary(
            uniqueKeysWithValues: topology.map { ($0.id, $0) })
        func depth(_ item: LocalLayerTopology) -> Int {
            var result = 0
            var parent = item.parentID
            var visited: Set<LayerID> = []
            while let id = parent,
                visited.insert(id).inserted,
                let next = byID[id]
            {
                result += 1
                parent = next.parentID
            }
            return result
        }
        for item in topology.sorted(by: {
            let left = depth($0)
            let right = depth($1)
            return left == right
                ? $0.index < $1.index
                : left < right
        }) {
            guard let layer = context.layers[item.id] else { continue }
            let parent = item.parentID.flatMap { context.layers[$0] }
            try? rollback.insert(
                layer,
                into: parent,
                at: item.index)
        }
        rollback.abort()
    }

    /// Ensure the compositor-root context (`.compositor`) and its root container exist.
    /// Idempotent. The root context's well-known id makes the render server compose
    /// every hosted window context beneath this container.
    package func ensureCompositorRoot() throws {
        if rootContext != nil { return }
        let context = try Context(id: .compositor, commitSink: commitSinkFactory())
        var rootID = LayerID(rawValue: 0)
        try context.transaction { transaction in
            let root = transaction.createLayer(LayerDescriptor(kind: .container))
            try transaction.insert(root)
            rootID = root.id
        }
        compositorRoot = rootID
        contextsByID[ContextID.compositor.rawValue] = context
        rootContext = context
    }

    /// Host `windowContext` beneath the compositor root: a `RemoteHostLayer`
    /// (kind `.host`, target = the window's context) inside a per-window container
    /// that is z-ordered into the root by `setWindowOrder`.
    private func hostContextInRoot(surfaceID: UInt64, windowContext: Context) throws {
        guard let rootContext else { return }
        let rootLayer = rootContext.importExistingLayer(id: compositorRoot)
        var hostID = LayerID(rawValue: 0)
        var containerID = LayerID(rawValue: 0)
        try rootContext.transaction { transaction in
            let container = transaction.createLayer(LayerDescriptor(kind: .container))
            let host = transaction.createLayer(
                LayerDescriptor(kind: .host, targetContextID: windowContext.id))
            // Establish the container's ancestry first. Besides matching the
            // back-to-front ownership order, this keeps transaction validation
            // from having to reason about a child whose new parent has not itself
            // been attached yet (the live Noctalia attach exposed that as a false
            // layerCycle rejection).
            try transaction.insert(container, into: rootLayer, at: UInt32.max)
            try transaction.insert(host, into: container, at: 0)
            hostID = host.id
            containerID = container.id
        }
        hostingBySurface[surfaceID] = (host: hostID, container: containerID)
        lastWindowOrder = nil
    }

    /// Publish the windows on screen: attach each listed window's container to
    /// the compositor root at its back-to-front z-index, and detach every other
    /// hosted window (minimized, on another space, locked away), which keeps its
    /// scene to reattach. The per-frame z-order sync, driven by the feeder.
    package func setWindowOrder(_ surfaceIDsBackToFront: [UInt64]) throws {
        guard surfaceIDsBackToFront != lastWindowOrder else { return }
        guard let rootContext else { return }
        let rootLayer = rootContext.importExistingLayer(id: compositorRoot)
        let shown = Set(surfaceIDsBackToFront)
        try rootContext.transaction { transaction in
            for (surfaceID, hosting) in hostingBySurface where !shown.contains(surfaceID) {
                let container = rootContext.importExistingLayer(id: hosting.container)
                try transaction.createExisting(container)
                try transaction.detach(container)
            }
            for (index, surfaceID) in surfaceIDsBackToFront.enumerated() {
                guard let hosting = hostingBySurface[surfaceID] else { continue }
                let container = rootContext.importExistingLayer(id: hosting.container)
                let host = rootContext.importExistingLayer(id: hosting.host)
                // Z-order publication is an authoritative topology snapshot, not
                // merely a move. Reassert both nodes so a prior atomic rejection or
                // transient detach cannot leave a mapped surface permanently absent.
                try transaction.createExisting(container)
                try transaction.createExisting(host)
                try transaction.insert(container, into: rootLayer, at: UInt32(index))
                try transaction.insert(host, into: container, at: 0)
            }
        }
        lastWindowOrder = surfaceIDsBackToFront
    }

    package func scene(for surfaceID: UInt64) -> WindowScene? {
        scenes[surfaceID]
    }

    /// The layer context a mapped window surface authors into (the target of its
    /// compositor-root host). The session-lock composition uses this to name the
    /// contexts the locked scanout path is allowed to compose. nil for an unknown or
    /// child surface.
    package func contextID(forSurface surfaceID: UInt64) -> ContextID? {
        contexts[surfaceID]?.id
    }

    private func context(for id: ContextID) throws(LayerError) -> Context {
        if let context = contextsByID[id.rawValue] {
            return context
        }
        let context = try Context(id: id, commitSink: commitSinkFactory())
        contextsByID[id.rawValue] = context
        return context
    }

    /// Self-allocating attach: create the window's own context and full scene tree
    /// (root → content → backing, plus a popup root), then host that context
    /// beneath the compositor root. The author mints every layer id (the scene
    /// feeder supplies only the surface id + frame). Returns the backing layer id (the
    /// surface's external-content target the feeder records for the content publish).
    @discardableResult
    package func surfaceAttached(surfaceID: UInt64, frame: GeometryRect = .zero) throws -> UInt64 {
        if let scene = scenes[surfaceID] {
            return scene.backingLayer?.rawValue ?? 0
        }
        try ensureCompositorRoot()
        let context = try Context(commitSink: commitSinkFactory())
        var rootID = LayerID(rawValue: 0)
        var contentID = LayerID(rawValue: 0)
        var popupID = LayerID(rawValue: 0)
        var backingID = LayerID(rawValue: 0)
        try context.transaction { transaction in
            let root = transaction.createLayer(
                .init(role: .windowRoot, frame: frame, shadow: Self.defaultWindowShadow))
            let content = transaction.createLayer(
                .init(
                    role: .windowContentViewport,
                    frame: GeometryRect(x: 0, y: 0, width: frame.width, height: frame.height)
                ))
            let popup = transaction.createLayer()
            let backing = transaction.createLayer(
                .init(
                    frame: GeometryRect(x: 0, y: 0, width: frame.width, height: frame.height)
                ))
            try transaction.insert(root)
            try transaction.insert(content, into: root, at: 0)
            try transaction.insert(popup, into: root, at: UInt32.max)
            try transaction.insert(backing, into: content, at: 0)

            var rootStyle = LayerPropertyUpdate.decomposedFrame(frame, actionPolicy: .default)
            rootStyle.shadow = Self.defaultWindowShadow
            rootStyle.cornerRadii = Self.windowCornerRadii
            try transaction.setProperties(rootStyle, for: root)

            var contentStyle = LayerPropertyUpdate.decomposedFrame(
                GeometryRect(x: 0, y: 0, width: frame.width, height: frame.height)
            )
            contentStyle.clip = .set(Self.clip(for: frame, squareTop: false))
            try transaction.setProperties(contentStyle, for: content)

            try transaction.setProperties(
                .decomposedFrame(
                    GeometryRect(x: 0, y: 0, width: frame.width, height: frame.height)),
                for: popup
            )

            rootID = root.id
            contentID = content.id
            popupID = popup.id
            backingID = backing.id
        }
        try hostContextInRoot(surfaceID: surfaceID, windowContext: context)
        contexts[surfaceID] = context
        contextsByID[context.id.rawValue] = context
        scenes[surfaceID] = WindowScene(
            surfaceID: surfaceID,
            rootLayer: rootID,
            contentLayer: contentID,
            popupLayer: popupID,
            backingLayer: backingID,
            frame: frame
        )
        return backingID.rawValue
    }

    package func surfaceDestroyed(surfaceID: UInt64) throws {
        if let hosting = hostingBySurface[surfaceID], let rootContext {
            let topology = captureTopology(
                in: rootContext,
                layerIDs: [hosting.host, hosting.container])
            do {
                try rootContext.transaction { transaction in
                    if let host = rootContext.layers[hosting.host] { try transaction.remove(host) }
                    if let container = rootContext.layers[hosting.container] {
                        try transaction.remove(container)
                    }
                }
            } catch {
                restoreTopology(topology, in: rootContext)
                throw error
            }
            hostingBySurface[surfaceID] = nil
            lastWindowOrder = nil
        }
        guard let context = contexts[surfaceID], let scene = scenes[surfaceID] else {
            return
        }
        let topology = captureTopology(
            in: context,
            layerIDs: Set(context.layers.keys))
        do {
            try context.transaction { transaction in
                if let backingID = scene.backingLayer, let backing = context.layers[backingID] {
                    try transaction.detach(backing)
                }
                if let popup = context.layers[scene.popupLayer] {
                    try transaction.remove(popup)
                }
                if let content = context.layers[scene.contentLayer] {
                    try transaction.remove(content)
                }
                if let root = context.layers[scene.rootLayer] {
                    try transaction.remove(root)
                }
            }
        } catch {
            restoreTopology(topology, in: context)
            throw error
        }
        contexts[surfaceID] = nil
        if !contexts.values.contains(where: { $0 === context }) {
            contextsByID[context.id.rawValue] = nil
        }
        scenes[surfaceID] = nil
        authoredLayouts[surfaceID] = nil
        motionStates[surfaceID] = nil
    }

    /// What a child surface parents under in its parent window's scene.
    package enum ChildSurfaceKind: Sendable {
        case subsurface  // under the parent's content viewport, composited with the window
        case popup  // under the parent's popup layer, above the window content
    }

    /// Attach a child surface (subsurface/popup) as a single backing layer in its
    /// parent window's context, parented under the parent's content or popup layer.
    /// Idempotent; returns the backing layer id (the content-publish target). No-ops
    /// to 0 if the parent has no scene yet. Adds a per-child sub-layer under the
    /// window's content/popup root.
    @discardableResult
    package func childSurfaceAttached(
        surfaceID: UInt64,
        parentSurfaceID: UInt64,
        kind: ChildSurfaceKind,
        frame: GeometryRect
    ) throws -> UInt64 {
        if let scene = scenes[surfaceID] { return scene.backingLayer?.rawValue ?? 0 }
        guard let parentContext = contexts[parentSurfaceID],
            let parentScene = scenes[parentSurfaceID]
        else {
            return 0
        }
        let hostLayerID = (kind == .popup) ? parentScene.popupLayer : parentScene.contentLayer
        var backingID = LayerID(rawValue: 0)
        try parentContext.transaction { transaction in
            let backing = transaction.createLayer(.init(frame: frame))
            let host = parentContext.importExistingLayer(id: hostLayerID)
            // Above the parent's own content (index 0) / earlier children; the
            // back-to-front child order is the order children attach + re-layout.
            try transaction.insert(backing, into: host, at: UInt32.max)
            try transaction.setProperties(.decomposedFrame(frame), for: backing)
            backingID = backing.id
        }
        childSurfaces.insert(surfaceID)
        contexts[surfaceID] = parentContext
        scenes[surfaceID] = WindowScene(
            surfaceID: surfaceID,
            rootLayer: parentScene.rootLayer,
            contentLayer: hostLayerID,
            popupLayer: parentScene.popupLayer,
            backingLayer: backingID,
            frame: frame
        )
        return backingID.rawValue
    }

    /// Reposition/resize a child surface's backing layer within its parent context.
    package func layoutChildSurface(surfaceID: UInt64, frame: GeometryRect) throws {
        guard childSurfaces.contains(surfaceID),
            let context = contexts[surfaceID], let scene = scenes[surfaceID],
            let backingID = scene.backingLayer
        else { return }
        let backing = context.importExistingLayer(id: backingID)
        try context.transaction { transaction in
            try transaction.setProperties(.decomposedFrame(frame), for: backing)
        }
    }

    /// Tear down a child surface: remove only its own backing layer; the parent
    /// window's scene is untouched (the child shares the parent's context). No-ops
    /// for a non-child surface id, so it is safe to call on every surface teardown.
    package func childSurfaceDetached(surfaceID: UInt64) throws {
        guard childSurfaces.contains(surfaceID),
            let context = contexts[surfaceID], let scene = scenes[surfaceID]
        else { return }
        if let backingID = scene.backingLayer, let backing = context.layers[backingID] {
            let topology = captureTopology(
                in: context,
                layerIDs: [backingID])
            do {
                try context.transaction { transaction in
                    try transaction.remove(backing)
                }
            } catch {
                restoreTopology(topology, in: context)
                throw error
            }
        }
        childSurfaces.remove(surfaceID)
        contexts[surfaceID] = nil
        scenes[surfaceID] = nil
        authoredLayouts[surfaceID] = nil
        motionStates[surfaceID] = nil
        // The context belongs to the parent window — never cleared here.
    }

    /// Author the window's layout. A `.spring` transition eases the frame from
    /// what it presents to `frame`; `.immediate` ends a frame motion in flight
    /// at `frame`; `.model` sets the model and leaves a motion running.
    package func applyLayout(
        surfaceID: UInt64,
        frame: GeometryRect,
        backingFrame: GeometryRect?,
        chromeInsets: WindowEdgeInsets = .zero,
        chromeFocused: Bool = false,
        transition: WindowLayoutTransition = .model
    ) throws {
        guard let context = contexts[surfaceID], var scene = scenes[surfaceID] else {
            return
        }
        let layout = AuthoredWindowLayout(
            frame: frame, backingFrame: backingFrame,
            chromeInsets: chromeInsets, chromeFocused: chromeFocused)
        var state = motionStates[surfaceID] ?? WindowMotionState()
        let springing: Bool
        switch transition {
        case .spring: springing = true
        case .immediate: springing = state.motionInFlight
        case .model: springing = false
        }
        guard springing || state.overlayStale || authoredLayouts[surfaceID] != layout else {
            return
        }
        let geometry = WindowSceneGeometry(frame: frame, chromeInsets: chromeInsets)
        var motion: GeometryMotion = .none
        switch transition {
        case .model:
            break
        case .immediate:
            if state.motionInFlight { motion = .end }
        case .spring(let spring):
            state.motionGeneration &+= 1
            let generation = state.motionGeneration
            let token = context.runtimeHost.presentationCompletions.register {
                [weak self] _ in
                guard let self, self.motionStates[surfaceID]?.motionGeneration == generation
                else { return }
                self.motionStates[surfaceID]?.motionInFlight = false
                self.motionStates[surfaceID]?.extent = nil
            }
            let from = state.geometry ?? geometry
            state.extent =
                (state.motionInFlight ? state.extent : nil).map {
                    $0.union(frame)
                } ?? from.frame.union(frame)
            motion = .spring(spring, token: token.rawValue, from: from)
        }
        try context.transaction { transaction in
            try applyGeometry(
                geometry,
                snapshot: state.snapshot, backingFrame: backingFrame,
                chromeInsets: chromeInsets, chromeFocused: chromeFocused,
                overlayOpacity: state.snapshotDissolving ? 0 : 1,
                motion: motion, scene: &scene,
                context: context, transaction: &transaction)
        }
        switch motion {
        case .none: break
        case .end:
            state.motionInFlight = false
            state.extent = nil
        case .spring: state.motionInFlight = true
        }
        state.geometry = geometry
        motionStates[surfaceID] = state
        scene.frame = frame
        scenes[surfaceID] = scene
        authoredLayouts[surfaceID] = layout
        motionStates[surfaceID]?.overlayStale = false
    }

    /// What the window's frame shows on screen: its presented values while a
    /// motion runs, else its model.
    package func presentedFrame(surfaceID: UInt64) -> GeometryRect? {
        guard let scene = scenes[surfaceID], let model = authoredLayouts[surfaceID]?.frame
        else { return nil }
        guard let presentedValue, motionStates[surfaceID]?.motionInFlight == true else {
            return model
        }
        let root = scene.rootLayer.rawValue
        return GeometryRect(
            x: presentedValue(root, .positionX) ?? model.x,
            y: presentedValue(root, .positionY) ?? model.y,
            width: presentedValue(root, .boundsW) ?? model.width,
            height: presentedValue(root, .boundsH) ?? model.height)
    }

    /// What the window's layers may cover while its frame motion runs: the
    /// union of every frame the motion continued from and its target. Nil at
    /// rest.
    package func motionExtent(surfaceID: UInt64) -> GeometryRect? {
        motionStates[surfaceID]?.extent
    }

    /// Whether any of the window's motions or effects is in flight.
    package func isAnimating(surfaceID: UInt64) -> Bool {
        guard let state = motionStates[surfaceID] else { return false }
        return state.motionInFlight || state.effectsInFlight > 0
    }

    /// Register a completion that ends one effect of `surfaceID`'s window,
    /// then runs `then`.
    private func effectCompletion(
        surfaceID: UInt64, context: Context,
        then: (@MainActor () -> Void)? = nil
    ) -> UInt64 {
        motionStates[surfaceID, default: WindowMotionState()].effectsInFlight += 1
        return context.runtimeHost.presentationCompletions.register { [weak self] _ in
            if let self, self.motionStates[surfaceID] != nil {
                self.motionStates[surfaceID]?.effectsInFlight -= 1
            }
            then?()
        }.rawValue
    }

    /// Animate the root between `from` and `to`, with every channel on
    /// `spring`: its origin, its scale (the root is anchored at its top-left
    /// corner), and its opacity. The model takes the `to` values.
    private func animateRoot(
        surfaceID: UInt64,
        from: (origin: GeometryPoint, scale: GeometryPoint, opacity: Double),
        to: (origin: GeometryPoint, scale: GeometryPoint, opacity: Double),
        spring: WindowSpring, token: UInt64
    ) throws {
        guard let context = contexts[surfaceID], let scene = scenes[surfaceID],
            let root = context.layers[scene.rootLayer]
        else { return }
        try context.transaction { transaction in
            var update = LayerPropertyUpdate(
                actionPolicy: .none, position: to.origin,
                transform: GeometryTransform.scale(x: to.scale.x, y: to.scale.y))
            update.opacity = to.opacity
            try transaction.setProperties(update, for: root)
            try Self.addSprings(
                [
                    (.positionX, from.origin.x, to.origin.x),
                    (.positionY, from.origin.y, to.origin.y),
                    (.opacity, from.opacity, to.opacity),
                ], spring: spring, token: token, to: root, transaction: &transaction)
            try transaction.add(
                .transform(
                    from: .scale(x: from.scale.x, y: from.scale.y),
                    to: .scale(x: to.scale.x, y: to.scale.y), duration: 0,
                    curve: .spring(
                        stiffness: spring.stiffness, damping: spring.damping,
                        mass: spring.mass, initialVelocity: 0),
                    completionToken: token),
                to: root)
        }
    }

    /// The root's origin when it shows `frame` scaled by `scale` about the
    /// frame's center.
    private static func origin(
        of frame: GeometryRect, scaledAboutCenterBy scale: Double
    ) -> GeometryPoint {
        GeometryPoint(
            x: frame.x + frame.width * (1 - scale) / 2,
            y: frame.y + frame.height * (1 - scale) / 2)
    }

    /// The scale an opening or departing window shows at its far end.
    private static let presenceScale = 0.95

    /// A window that maps fades in from transparent and scales up from 0.95
    /// about its center, on `spring`.
    package func opened(surfaceID: UInt64, spring: WindowSpring) throws {
        guard let context = contexts[surfaceID], let frame = authoredLayouts[surfaceID]?.frame
        else { return }
        let token = effectCompletion(surfaceID: surfaceID, context: context)
        let scale = Self.presenceScale
        try animateRoot(
            surfaceID: surfaceID,
            from: (
                Self.origin(of: frame, scaledAboutCenterBy: scale),
                GeometryPoint(x: scale, y: scale), 0
            ),
            to: (GeometryPoint(x: frame.x, y: frame.y), GeometryPoint(x: 1, y: 1), 1),
            spring: spring, token: token)
    }

    /// Scale and fade the window into `target`, ending its frame motion.
    /// `onFinish` runs once the animation ends, for the caller to detach the
    /// window.
    package func minimize(
        surfaceID: UInt64, toward target: GeometryRect, spring: WindowSpring,
        onFinish: @escaping @MainActor () -> Void
    ) throws {
        guard let context = contexts[surfaceID],
            let frame = presentedFrame(surfaceID: surfaceID)
        else {
            onFinish()
            return
        }
        try endFrameMotion(surfaceID: surfaceID, at: frame)
        let token = effectCompletion(surfaceID: surfaceID, context: context, then: onFinish)
        let scale = GeometryPoint(
            x: target.width / max(1, frame.width), y: target.height / max(1, frame.height))
        try animateRoot(
            surfaceID: surfaceID,
            from: (GeometryPoint(x: frame.x, y: frame.y), GeometryPoint(x: 1, y: 1), 1),
            to: (GeometryPoint(x: target.x, y: target.y), scale, 0),
            spring: spring, token: token)
    }

    /// The reverse of `minimize`: the window grows out of `source` back to its
    /// frame.
    package func restore(
        surfaceID: UInt64, from source: GeometryRect, spring: WindowSpring
    ) throws {
        guard let context = contexts[surfaceID], let frame = authoredLayouts[surfaceID]?.frame
        else { return }
        let token = effectCompletion(surfaceID: surfaceID, context: context)
        let scale = GeometryPoint(
            x: source.width / max(1, frame.width), y: source.height / max(1, frame.height))
        try animateRoot(
            surfaceID: surfaceID,
            from: (GeometryPoint(x: source.x, y: source.y), scale, 0),
            to: (GeometryPoint(x: frame.x, y: frame.y), GeometryPoint(x: 1, y: 1), 1),
            spring: spring, token: token)
    }

    /// End the window's frame motion at `frame`, which becomes its model.
    package func endFrameMotion(surfaceID: UInt64, at frame: GeometryRect) throws {
        guard let layout = authoredLayouts[surfaceID] else { return }
        try applyLayout(
            surfaceID: surfaceID, frame: frame, backingFrame: layout.backingFrame,
            chromeInsets: layout.chromeInsets, chromeFocused: layout.chromeFocused,
            transition: .immediate)
    }

    /// Turn the window's scene into a departing scene: it leaves the surface's
    /// identity, keeps its layers over the snapshot already covering its
    /// content, and fades out while scaling to 0.95 about its center on
    /// `spring`. Returns the departing scene's key, the id `setWindowOrder`
    /// and `surfaceDestroyed` take for it; `onFinish` runs with that key once
    /// the fade ends.
    package func depart(
        surfaceID: UInt64, spring: WindowSpring,
        onFinish: @escaping @MainActor (UInt64) -> Void
    ) throws -> UInt64? {
        guard let context = contexts[surfaceID], scenes[surfaceID] != nil,
            let frame = presentedFrame(surfaceID: surfaceID)
        else { return nil }
        try endFrameMotion(surfaceID: surfaceID, at: frame)
        let key = nextDepartingKey
        nextDepartingKey &+= 1
        contexts[key] = contexts.removeValue(forKey: surfaceID)
        scenes[key] = scenes.removeValue(forKey: surfaceID)
        hostingBySurface[key] = hostingBySurface.removeValue(forKey: surfaceID)
        authoredLayouts[key] = authoredLayouts.removeValue(forKey: surfaceID)
        motionStates[key] = motionStates.removeValue(forKey: surfaceID)
        if let order = lastWindowOrder {
            let renamed = order.map { $0 == surfaceID ? key : $0 }
            try setWindowOrder(renamed)
        }
        let token = effectCompletion(surfaceID: key, context: context) { onFinish(key) }
        let scale = Self.presenceScale
        try animateRoot(
            surfaceID: key,
            from: (GeometryPoint(x: frame.x, y: frame.y), GeometryPoint(x: 1, y: 1), 1),
            to: (
                Self.origin(of: frame, scaledAboutCenterBy: scale),
                GeometryPoint(x: scale, y: scale), 0
            ),
            spring: spring, token: token)
        return key
    }

    /// Begin a tiling content crossfade: create a transient snapshot-overlay layer (a
    /// sibling above the backing under `content`) showing the frozen pre-tile snapshot,
    /// opaque, on exactly the pixels it was taken from. A tile motion scales it with the
    /// content viewport; `dissolveSnapshot` fades it into the client's new buffer, and
    /// `endContentCrossfade` removes it at settle.
    package func beginContentCrossfade(
        surfaceID: UInt64,
        snapshotHandle: UInt64
    ) throws(HostCallError) {
        guard let context = contexts[surfaceID], var scene = scenes[surfaceID]
        else { throw .failed }
        do {
            let previousTopology =
                scene.overlaySnapshotLayer.map {
                    captureTopology(in: context, layerIDs: [$0])
                } ?? []
            var overlayID: LayerID? = nil
            do {
                try context.transaction { transaction in
                    guard context.layers[scene.contentLayer] != nil else {
                        throw HostCallError.failed
                    }
                    // Replacement is one accepted topology mutation: there is never a
                    // committed state with neither the old nor new overlay because a
                    // superseding transition happened to fail halfway through.
                    if let existing = scene.overlaySnapshotLayer,
                        let layer = context.layers[existing]
                    {
                        try transaction.remove(layer)
                    }
                    let overlay = transaction.createLayer(
                        .init(
                            initialContent: .snapshot(
                                SnapshotContent(
                                    handle: snapshotHandle,
                                    resourceHostHandle: context.commitSink.resourceHostHandle,
                                    resourceLifetime: context.runtimeHost.resourceLifetime,
                                    retain: false))
                        ))
                    overlayID = overlay.id
                    try transaction.insert(
                        overlay, into: context.layers[scene.contentLayer]!, at: 1)
                }
            } catch {
                restoreTopology(
                    previousTopology,
                    in: context,
                    removing: Set(overlayID.map { [$0] } ?? []))
                throw error
            }
            scene.overlaySnapshotLayer = overlayID
            scenes[surfaceID] = scene
            // The snapshot shows the buffer as last authored, filling the content
            // viewport of the last authored frame.
            let capture = authoredLayouts[surfaceID].map { layout in
                let viewport =
                    WindowSceneGeometry(frame: layout.frame, chromeInsets: layout.chromeInsets)
                    .contentViewport
                return SnapshotCapture(
                    backing: layout.backingFrame
                        ?? GeometryRect(x: 0, y: 0, width: viewport.width, height: viewport.height),
                    viewport: GeometrySize(width: viewport.width, height: viewport.height))
            }
            motionStates[surfaceID, default: WindowMotionState()].snapshot = capture
            motionStates[surfaceID]?.snapshotDissolving = false
            motionStates[surfaceID]?.overlayStale = true
        } catch {
            throw .failed
        }
    }

    /// Remove the snapshot-overlay layer and clear the scene's crossfade state.
    package func endContentCrossfade(surfaceID: UInt64) throws(HostCallError) {
        guard let context = contexts[surfaceID], var scene = scenes[surfaceID] else { return }
        do {
            let topology =
                scene.overlaySnapshotLayer.map {
                    captureTopology(in: context, layerIDs: [$0])
                } ?? []
            do {
                if let overlayID = scene.overlaySnapshotLayer,
                    let overlay = context.layers[overlayID]
                {
                    try context.transaction { transaction in try transaction.remove(overlay) }
                }
            } catch {
                restoreTopology(topology, in: context)
                throw error
            }
            scene.overlaySnapshotLayer = nil
            scenes[surfaceID] = scene
            motionStates[surfaceID]?.snapshot = nil
            motionStates[surfaceID]?.snapshotDissolving = false
            motionStates[surfaceID]?.overlayStale = true
        } catch {
            throw .failed
        }
    }

    /// Dissolve the snapshot overlay into the live content beneath it on
    /// `spring`, then remove it. `onFinish` runs once the overlay is gone, for
    /// the caller to release the snapshot.
    package func dissolveSnapshot(
        surfaceID: UInt64,
        spring: WindowSpring,
        onFinish: @escaping @MainActor () -> Void
    ) throws {
        guard let context = contexts[surfaceID], let scene = scenes[surfaceID],
            let overlayID = scene.overlaySnapshotLayer, let overlay = context.layers[overlayID],
            motionStates[surfaceID]?.snapshotDissolving != true
        else { return }
        let token = effectCompletion(surfaceID: surfaceID, context: context) {
            [weak self] in
            guard let self else { return }
            // A newer capture replaced the overlay this dissolve faded.
            if self.scenes[surfaceID]?.overlaySnapshotLayer == overlayID {
                try? self.endContentCrossfade(surfaceID: surfaceID)
            }
            onFinish()
        }
        motionStates[surfaceID]?.snapshotDissolving = true
        try context.transaction { transaction in
            try transaction.setProperties(LayerPropertyUpdate(opacity: 0), for: overlay)
            try Self.addSprings(
                [(.opacity, 1, 0)], spring: spring, token: token, to: overlay,
                transaction: &transaction)
        }
    }

    package func setContent(
        surfaceID: UInt64,
        content: LayerContent,
        contentSample: ContentSample? = nil
    ) throws {
        guard let context = contexts[surfaceID], let scene = scenes[surfaceID] else {
            return
        }
        try context.transaction { transaction in
            let targetID = scene.backingLayer ?? scene.contentLayer
            guard let target = context.layers[targetID] else {
                return
            }
            try transaction.setProperties(
                LayerPropertyUpdate(content: content, contentSample: contentSample), for: target)
        }
    }

    package func setBackgroundEffect(
        surfaceID: UInt64,
        enabled: Bool,
        regions: BackgroundEffectRegions = BackgroundEffectRegions()
    ) throws {
        guard let context = contexts[surfaceID], let scene = scenes[surfaceID] else {
            return
        }
        try context.transaction { transaction in
            let targetID = scene.backingLayer ?? scene.contentLayer
            guard let target = context.layers[targetID] else {
                return
            }
            try transaction.setProperties(
                LayerPropertyUpdate(backgroundEffect: enabled, backgroundEffectRegions: regions),
                for: target)
        }
    }

    /// Repaint the traffic-light cluster for a hover/press change, independent of layout.
    /// `hovered`/`pressed` are 1-based button codes (0 = none, 1 = close, 2 = minimize,
    /// 3 = maximize). The cluster is repainted only when the pair actually changes.
    package func setChromeButtonState(surfaceID: UInt64, hovered: UInt32, pressed: UInt32)
        throws(HostCallError)
    {
        guard let context = contexts[surfaceID], var scene = scenes[surfaceID] else { return }
        guard scene.titlebarButtonsHovered != hovered || scene.titlebarButtonsPressed != pressed
        else { return }
        defer { scenes[surfaceID] = scene }
        scene.titlebarButtonsHovered = hovered
        scene.titlebarButtonsPressed = pressed
        guard let buttonID = scene.titlebarButtonLayer, let buttonLayer = context.layers[buttonID]
        else {
            return
        }
        let focused = scene.titlebarButtonsFocused ?? false
        do {
            try context.transaction { transaction in
                try transaction.setPaintCommands(
                    Self.trafficLightCommands(
                        focused: focused,
                        hovered: hovered,
                        pressed: pressed,
                        titlebarHeight: Float(scene.titlebarHeight)
                    ),
                    width: Float(Self.trafficLightClusterWidth),
                    height: Float(scene.titlebarHeight),
                    for: buttonLayer
                )
            }
        } catch {
            throw .failed
        }
    }

    /// Apply client-authored `wp_alpha_modifier_v1` state to the surface
    /// backing only. Window-manager opacity continues to live on the scene
    /// root, so server-owned transitions multiply with client content alpha
    /// instead of overwriting it.
    package func setContentOpacity(
        surfaceID: UInt64,
        opacity: Double
    ) throws {
        guard let context = contexts[surfaceID],
            let scene = scenes[surfaceID],
            let target = context.layers[
                scene.backingLayer ?? scene.contentLayer]
        else {
            return
        }
        try context.transaction { transaction in
            try transaction.setProperties(
                LayerPropertyUpdate(opacity: opacity),
                for: target)
        }
    }

    /// Hairline window outline drawn on the root of a decorated window.
    private static let windowBorderColor = Color(0, 0, 0, 0.35)
    /// Hairline window-outline stroke. Drawn over the edge (the content runs
    /// edge-to-edge), so it is a fixed width independent of the content insets.
    private static let windowBorderWidth: Float = 1

    private static var windowCornerRadii: CornerRadii {
        CornerRadii(uniform: windowCornerRadius)
    }

    private static var defaultWindowShadow: Shadow {
        Shadow(
            offsetX: 0,
            offsetY: 18,
            blurRadius: 40,
            cornerRadius: Double(windowCornerRadius),
            opacity: 0.30,
            color: Color(0, 0, 0, 1)
        )
    }

    /// The content clip. For a decorated window the top corners are square so the
    /// content meets the titlebar flush (the titlebar rounds the window's top); the
    /// bottom corners round to form the window's bottom. A borderless window rounds
    /// all four (it has no titlebar to provide the top).
    private static func clip(for frame: GeometryRect, squareTop: Bool) -> ClipOp {
        ClipOp(
            rectX: 0,
            rectY: 0,
            rectW: Float(frame.width),
            rectH: Float(frame.height),
            radiusTL: squareTop ? 0 : windowCornerRadius,
            radiusTR: squareTop ? 0 : windowCornerRadius,
            radiusBR: windowCornerRadius,
            radiusBL: windowCornerRadius,
            antiAlias: true
        )
    }

    /// What a layout pass does to the window's motion.
    private enum GeometryMotion {
        case none
        /// Remove the motion in flight.
        case end
        /// Ease from `from` with `spring`, every animation carrying `token`.
        case spring(WindowSpring, token: UInt64, from: WindowSceneGeometry)
    }

    /// The key paths a scaled layer's motion animates: its origin and scale.
    private static let scaledKeyPaths: [LayerAnimationKeyPath] = [
        .positionX, .positionY, .transform,
    ]

    /// Spring a layer anchored at its top-left corner from scale `from` to scale
    /// `to`, its position `origin` scaled along, so it stays pinned to the
    /// content's corner.
    private static func addScaledMotion(
        origin: GeometryPoint, from: GeometryPoint, to: GeometryPoint,
        spring: WindowSpring, token: UInt64,
        to layer: Layer, transaction: inout LayerTransaction
    ) throws {
        try addSprings(
            [
                (.positionX, origin.x * from.x, origin.x * to.x),
                (.positionY, origin.y * from.y, origin.y * to.y),
            ], spring: spring, token: token, to: layer, transaction: &transaction)
        try transaction.add(
            .transform(
                from: .scale(x: from.x, y: from.y), to: .scale(x: to.x, y: to.y), duration: 0,
                curve: .spring(
                    stiffness: spring.stiffness, damping: spring.damping,
                    mass: spring.mass, initialVelocity: 0),
                completionToken: token),
            to: layer)
    }

    /// Add one spring per changed-or-not key path, so a new motion replaces
    /// every animation of the one before it and its token tracks all of them.
    private static func addSprings(
        _ values: [(LayerAnimationKeyPath, Double, Double)],
        spring: WindowSpring, token: UInt64,
        to layer: Layer, transaction: inout LayerTransaction
    ) throws {
        for (keyPath, from, to) in values {
            try transaction.add(
                .scalar(
                    keyPath: keyPath, from: from, to: to, duration: 0,
                    curve: .spring(
                        stiffness: spring.stiffness, damping: spring.damping,
                        mass: spring.mass, initialVelocity: 0),
                    completionToken: token),
                to: layer)
        }
    }

    private static func endMotion(
        on layer: Layer, keyPaths: [LayerAnimationKeyPath], transaction: inout LayerTransaction
    ) throws {
        for keyPath in keyPaths {
            try transaction.removeAnimation(for: keyPath, from: layer)
        }
    }

    private func applyGeometry(
        _ geometry: WindowSceneGeometry,
        snapshot: SnapshotCapture?,
        backingFrame: GeometryRect?,
        chromeInsets: WindowEdgeInsets,
        chromeFocused: Bool,
        overlayOpacity: Double,
        motion: GeometryMotion,
        scene: inout WindowScene,
        context: Context,
        transaction: inout LayerTransaction
    ) throws {
        // Crisp-chrome scale-on-animate: the root (shadow, corner radii) is authored at
        // the real outer size, so it stays sharp while a motion eases it; clips and the
        // titlebar backdrop follow the presented bounds with their radii in points.
        // Client pixels rest at their committed logical size; a motion scales them with
        // the content viewport and lands on identity. With zero insets the content
        // viewport is the full frame.
        let frame = geometry.frame
        let contentViewport = geometry.contentViewport
        let rootKeyPaths: [LayerAnimationKeyPath] = [.positionX, .positionY, .boundsW, .boundsH]
        let sizeKeyPaths: [LayerAnimationKeyPath] = [.boundsW, .boundsH]

        // Whether this window carries server-drawn chrome (a titlebar reservation).
        let hasChrome = chromeInsets.top > 0

        // Root: the real outer frame, no scale → crisp shadow + corner radii at the
        // true size. A decorated window also gets a hairline border — the visible
        // window outline.
        if let root = context.layers[scene.rootLayer] {
            // The root's transform and opacity belong to the open, minimize,
            // and close effects.
            var update = LayerPropertyUpdate.decomposedFrame(frame, actionPolicy: .none)
            update.shadow = Self.defaultWindowShadow
            update.cornerRadii = Self.windowCornerRadii
            let border: BorderEdge =
                hasChrome
                ? BorderEdge(width: Self.windowBorderWidth, color: Self.windowBorderColor)
                : .none
            update.borderTop = border
            update.borderRight = border
            update.borderBottom = border
            update.borderLeft = border
            try transaction.setProperties(update, for: root)
            switch motion {
            case .none: break
            case .end:
                try Self.endMotion(on: root, keyPaths: rootKeyPaths, transaction: &transaction)
            case .spring(let spring, let token, let from):
                try Self.addSprings(
                    [
                        (.positionX, from.frame.x, frame.x), (.positionY, from.frame.y, frame.y),
                        (.boundsW, from.frame.width, frame.width),
                        (.boundsH, from.frame.height, frame.height),
                    ], spring: spring, token: token, to: root, transaction: &transaction)
            }
        }
        // Content: the inset content viewport within the frame, no scale, rounded-corner
        // clip at the viewport size → crisp corners that clip the live backing below.
        let contentLocalFrame = GeometryRect(
            x: 0, y: 0, width: contentViewport.width, height: contentViewport.height)
        // Popup: sibling of content under root, anchored at the content origin (popups are
        // positioned in content-local coordinates) and unclipped so they may overflow the
        // window's rounded corners.
        for (layerID, clipped) in [(scene.contentLayer, true), (scene.popupLayer, false)] {
            guard let layer = context.layers[layerID] else { continue }
            var update = LayerPropertyUpdate.decomposedFrame(contentViewport, actionPolicy: .none)
            if clipped {
                update.transform = GeometryTransform.identity
                // A chromed window rounds only its bottom corners (the titlebar
                // provides the rounded top); the seam where content meets the
                // titlebar stays square and flush. A borderless window rounds all
                // four corners since it has no titlebar above it.
                update.clip = .set(Self.clip(for: contentLocalFrame, squareTop: hasChrome))
            }
            try transaction.setProperties(update, for: layer)
            switch motion {
            case .none: break
            case .end:
                try Self.endMotion(on: layer, keyPaths: sizeKeyPaths, transaction: &transaction)
            case .spring(let spring, let token, let from):
                try Self.addSprings(
                    [
                        (.boundsW, from.contentViewport.width, contentViewport.width),
                        (.boundsH, from.contentViewport.height, contentViewport.height),
                    ], spring: spring, token: token, to: layer, transaction: &transaction)
            }
        }
        // The live client backing rests at its committed logical geometry. A motion
        // scales it with the content viewport relative to where the motion lands, so
        // the client's buffer for the new size fills the eased frame and reaches
        // identity at rest, whatever size the client chose.
        if let backingFrame {
            let backingUpdate = LayerPropertyUpdate(
                actionPolicy: .none,
                position: GeometryPoint(x: backingFrame.x, y: backingFrame.y),
                bounds: GeometrySize(width: backingFrame.width, height: backingFrame.height),
                anchorPoint: GeometryPoint(x: 0, y: 0),
                transform: GeometryTransform.identity
            )
            if let backingID = scene.backingLayer, let backing = context.layers[backingID] {
                try transaction.setProperties(backingUpdate, for: backing)
                switch motion {
                case .none: break
                case .end:
                    try Self.endMotion(
                        on: backing, keyPaths: Self.scaledKeyPaths, transaction: &transaction)
                case .spring(let spring, let token, let from):
                    let start = from.contentScale(
                        from: GeometrySize(
                            width: contentViewport.width, height: contentViewport.height))
                    try Self.addScaledMotion(
                        origin: GeometryPoint(x: backingFrame.x, y: backingFrame.y),
                        from: start, to: GeometryPoint(x: 1, y: 1),
                        spring: spring, token: token, to: backing, transaction: &transaction)
                }
            }
        }
        // The snapshot overlay scales with the content viewport from where it was
        // captured, starting on exactly the pixels it replaced.
        if let overlayID = scene.overlaySnapshotLayer, let overlay = context.layers[overlayID] {
            let capture =
                snapshot
                ?? SnapshotCapture(
                    backing: backingFrame
                        ?? GeometryRect(
                            x: 0, y: 0, width: contentViewport.width,
                            height: contentViewport.height),
                    viewport: GeometrySize(
                        width: contentViewport.width, height: contentViewport.height))
            let scale = geometry.contentScale(from: capture.viewport)
            var overlayUpdate = LayerPropertyUpdate(
                actionPolicy: .none,
                position: GeometryPoint(
                    x: capture.backing.x * scale.x, y: capture.backing.y * scale.y),
                bounds: GeometrySize(
                    width: capture.backing.width, height: capture.backing.height),
                anchorPoint: GeometryPoint(x: 0, y: 0),
                transform: GeometryTransform.scale(x: scale.x, y: scale.y))
            overlayUpdate.opacity = overlayOpacity
            try transaction.setProperties(overlayUpdate, for: overlay)
            switch motion {
            case .none: break
            case .end:
                try Self.endMotion(
                    on: overlay, keyPaths: Self.scaledKeyPaths, transaction: &transaction)
            case .spring(let spring, let token, let from):
                try Self.addScaledMotion(
                    origin: GeometryPoint(x: capture.backing.x, y: capture.backing.y),
                    from: from.contentScale(from: capture.viewport), to: scale,
                    spring: spring, token: token, to: overlay, transaction: &transaction)
            }
        }

        // Titlebar — the server-drawn `NSThemeFrame` titlebar band across the top inset,
        // a `.titlebar` backdrop material (the NSVisualEffectView analog) whose
        // `isEmphasized` tracks key-window focus. Created lazily for a decorated window,
        // laid out each frame to the eased frame width, and torn down when the window goes
        // borderless. The bottom corners are square so it meets the content cleanly; the
        // top corners match the window radius.
        if hasChrome {
            let titlebarFrame = GeometryRect(
                x: 0, y: 0, width: frame.width, height: chromeInsets.top)
            let titlebar: Layer
            if let existing = scene.titlebarLayer, let layer = context.layers[existing] {
                titlebar = layer
            } else {
                let created = transaction.createLayer(.init(frame: titlebarFrame))
                if let root = context.layers[scene.rootLayer] {
                    // Content must composite before chrome. In particular, a
                    // client background-effect pass must never sample or redraw
                    // the titlebar/traffic lights. Popup remains the final child.
                    try transaction.insert(created, into: root, at: 1)
                }
                scene.titlebarLayer = created.id
                titlebar = created
            }
            var update = LayerPropertyUpdate.decomposedFrame(titlebarFrame, actionPolicy: .none)
            update.transform = GeometryTransform.identity
            update.cornerRadii = CornerRadii(
                tl: Self.windowCornerRadius,
                tr: Self.windowCornerRadius,
                br: 0,
                bl: 0
            )
            // Per-corner backdrop rounding: the titlebar rounds only its top
            // corners (matching the window's top) and stays square along the
            // bottom so it meets the content flush at the seam. The explicit
            // shape rect must be non-zero — a zero shape rect would collapse the
            // rounded-clip mask to nothing.
            update.backdropMaterial = BackdropMaterial(
                material: .titlebar,
                emphasized: chromeFocused,
                shapeKind: .rrect,
                opacity: 1,
                shapeRect: SIMD4<Float>(0, 0, Float(frame.width), Float(chromeInsets.top)),
                shapeRadius: SIMD4<Float>(Self.windowCornerRadius, Self.windowCornerRadius, 0, 0)
            )
            try transaction.setProperties(update, for: titlebar)
            switch motion {
            case .none: break
            case .end:
                try Self.endMotion(on: titlebar, keyPaths: [.boundsW], transaction: &transaction)
            case .spring(let spring, let token, let from):
                try Self.addSprings(
                    [(.boundsW, from.frame.width, frame.width)],
                    spring: spring, token: token, to: titlebar, transaction: &transaction)
            }

            // Traffic-light controls: a fixed-size paint layer in the titlebar holding the
            // close/minimize/maximize circles. Position is leading-fixed (independent of
            // window width), so it is laid out once and only repainted when key-window focus
            // flips — never per resize frame. Circle positions mirror
            // `NucleusCompositorServer.WindowFrameView.ButtonLayout`, the canonical button geometry.
            let clusterFrame = GeometryRect(
                x: 0, y: 0, width: Self.trafficLightClusterWidth, height: chromeInsets.top)
            let buttonLayer: Layer
            if let existing = scene.titlebarButtonLayer, let layer = context.layers[existing] {
                buttonLayer = layer
            } else {
                let created = transaction.createLayer(.init(frame: clusterFrame))
                try transaction.insert(created, into: titlebar, at: 0)
                scene.titlebarButtonLayer = created.id
                scene.titlebarButtonsFocused = nil
                buttonLayer = created
            }
            try transaction.setProperties(
                .decomposedFrame(clusterFrame, actionPolicy: .none), for: buttonLayer)
            scene.titlebarHeight = chromeInsets.top
            // Hover/press are driven independently by `setChromeButtonState`; a layout pass
            // only needs to repaint when key-window focus flips, carrying the current
            // hover/press state forward.
            if scene.titlebarButtonsFocused != chromeFocused {
                try transaction.setPaintCommands(
                    Self.trafficLightCommands(
                        focused: chromeFocused,
                        hovered: scene.titlebarButtonsHovered,
                        pressed: scene.titlebarButtonsPressed,
                        titlebarHeight: Float(chromeInsets.top)
                    ),
                    width: Float(Self.trafficLightClusterWidth),
                    height: Float(chromeInsets.top),
                    for: buttonLayer
                )
                scene.titlebarButtonsFocused = chromeFocused
            }
        } else if let existing = scene.titlebarLayer {
            if let buttonID = scene.titlebarButtonLayer, let layer = context.layers[buttonID] {
                try transaction.remove(layer)
            }
            scene.titlebarButtonLayer = nil
            scene.titlebarButtonsFocused = nil
            scene.titlebarButtonsHovered = 0
            scene.titlebarButtonsPressed = 0
            scene.titlebarHeight = 0
            if let layer = context.layers[existing] {
                try transaction.remove(layer)
            }
            scene.titlebarLayer = nil
        }
    }

    // Traffic-light geometry — mirrors `NucleusCompositorServer.WindowFrameView.ButtonLayout`, which is
    // the canonical owner of button hit geometry; keep these in sync.
    private static let trafficLightDiameter: Double = 12
    private static let trafficLightSpacing: Double = 20
    private static let trafficLightLeadingInset: Double = 20
    private static let trafficLightClusterWidth: Double = 72

    // Live traffic-light hues (close / minimize / maximize), and the inactive grey a
    // non-key window's buttons settle to. Hovering the cluster lights every button to its
    // live hue (the macOS "show controls on hover" affordance); the pressed button darkens.
    private static let trafficLightColors: [Color] = [
        Color(1.0, 0.373, 0.341, 1), Color(0.996, 0.737, 0.180, 1), Color(0.157, 0.784, 0.251, 1),
    ]
    private static let trafficLightInactive = Color(0.333, 0.333, 0.333, 1)

    private static func trafficLightCommands(
        focused: Bool,
        hovered: UInt32,
        pressed: UInt32,
        titlebarHeight: Float
    ) -> [PaintCommand] {
        let d = Float(trafficLightDiameter)
        let y = (titlebarHeight - d) / 2
        // Any hover over the cluster lights all three buttons (matches AppKit, which reveals
        // the controls together when the pointer enters the group).
        let anyHover = hovered != 0
        var commands: [PaintCommand] = []
        for index in 0..<trafficLightColors.count {
            let code = UInt32(index + 1)
            var color = (focused || anyHover) ? trafficLightColors[index] : trafficLightInactive
            if code == pressed {
                color = Color(color.r * 0.7, color.g * 0.7, color.b * 0.7, color.a)
            }
            let centerX = Float(trafficLightLeadingInset + Double(index) * trafficLightSpacing)
            commands.append(
                PaintCommand(
                    kind: .roundedRect,
                    x: centerX - d / 2,
                    y: y,
                    w: d,
                    h: d,
                    radius: d / 2,
                    color: color
                ))
        }
        return commands
    }
}
