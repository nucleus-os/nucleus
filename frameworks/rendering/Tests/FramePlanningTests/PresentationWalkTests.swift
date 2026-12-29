import RenderModel
import Testing

@testable import FramePlanning

// emission — a backdrop ExecSpec, the resolved content TextureQuads (with
// rounded-clip mask + opacity + the foreground-vibrancy reference to the ancestor
// backdrop group), and a decoration shadow — plus the geometry projection. Pure
// Swift; the GPU render of the plan is covered by the Renderer suite.
@Suite struct PresentationWalkTests {
    static func layer(
        _ id: UInt64, kind: LayerKind = .container,
        x: Float, y: Float, w: Float, h: Float,
        opacity: Float = 1
    ) -> LayerCreated {
        LayerCreated(
            nodeId: id,
            kind: kind,
            position: Point2D(x: x, y: y),
            anchorPoint: Point2D(x: 0, y: 0),
            opacity: opacity,
            bounds: Bounds(w: w, h: h))
    }

    static func apply(_ transaction: Transaction, to tree: inout LayerTree) {
        if case .failure(let error) = TransactionApplier.apply(
            transaction,
            to: &tree)
        {
            Issue.record("tree setup transaction failed: \(error)")
        }
    }

    /// A rounded window at rest ends where its mask does and samples all of its
    /// buffer and nothing past it, to the bit: content the least short of its
    /// mask draws the rounded edge another way. One whose left and top are cut
    /// still ends with both.
    @Test(arguments: [1.25, 1.5, 1.75, 4.0 / 3.0], [Float(0), 8])
    func anAlignedWindowFillsItsRoundedMask(scale: Double, cut: Float) throws {
        let target = RenderTarget(
            outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 2000, height: 2000),
            pixelSize: PixelSize(
                width: UInt32((2000 * scale).rounded()), height: UInt32((2000 * scale).rounded())),
            scale: 1, fractionalScale: scale, overlayUsableArea: UsableArea())
        var tree = LayerTree()
        var create = Transaction(contextId: compositorContextId)
        for index in 0..<64 {
            let id = UInt64(index + 1)
            let size = Bounds(w: Float(40 + index * 7), h: Float(33 + index * 5))
            var window = Self.layer(
                id, x: Float(index * 23) + 0.25, y: Float(index * 17) + 0.5, w: size.w, h: size.h)
            window.initialContent = .external(ClientSurfaceID(raw: 5))
            create.created.append(window)
            create.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
            var style = LayerPropertyUpdate(nodeId: id)
            style.clip = .some(
                RenderClip(
                    rect: (cut, cut, size.w - cut, size.h - cut), radii: (12, 12, 12, 12),
                    antiAlias: true, transform: .identity))
            style.contentSample = ContentSample(
                sourceSurfaceId: 5, srcSize: (1003, 701), logicalSize: size,
                opaqueFullSurface: false)
            create.propertyUpdates.append(style)
        }
        Self.apply(create, to: &tree)
        let plan = PresentationWalk.buildFramePlan(
            tree: tree, target: target, frame: FrameInfo(outputId: 1))
        #expect(plan.ops.count == 64)
        for case .textureQuad(let quad) in plan.ops {
            let mask = try #require(quad.maskRRect).rect
            #expect(mask.x + mask.w == quad.dst.x + quad.dst.w)
            #expect(mask.y + mask.h == quad.dst.y + quad.dst.h)
            let source = try #require(quad.src)
            #expect(source.x + source.w == 1003)
            #expect(source.y + source.h == 701)
            guard cut == 0 else { continue }
            #expect(mask == quad.dst)
            #expect(source == PlanRect(x: 0, y: 0, w: 1003, h: 701))
        }
    }

    /// A transform scales the whole decoration, so its corners and blur stay
    /// what they are in the layer's own pixels. Resizing the layer moves the
    /// shadow's edges alone.
    @Test func aShadowIsScaledWithItsLayer() throws {
        var tree = LayerTree()
        var layer = Self.layer(1, x: 40, y: 40, w: 80, h: 64)
        layer.visualStyle = VisualStyle(
            shadow: LayerShadow(
                offsetX: 4, offsetY: 8, blurRadius: 8, spreadRadius: 2,
                color: .init(0, 0, 0, 0.5)))
        var create = Transaction(contextId: compositorContextId)
        create.created = [layer]
        create.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        Self.apply(create, to: &tree)
        let target = RenderTarget(
            outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 200, height: 200),
            pixelSize: PixelSize(width: 300, height: 300),
            scale: 1, fractionalScale: 1.5, overlayUsableArea: UsableArea())
        func quad() throws -> ShadowQuad {
            let plan = PresentationWalk.buildFramePlan(
                tree: tree, target: target, frame: FrameInfo(outputId: 1))
            let shadows = plan.ops.compactMap { op -> ShadowQuad? in
                if case .shadowQuad(let shadow) = op { return shadow }
                return nil
            }
            return try #require(shadows.first)
        }
        let initial = try quad()
        #expect(initial.shape == PlanRect(x: 63, y: 69, w: 126, h: 102))
        #expect(initial.dst == PlanRect(x: 45, y: 51, w: 162, h: 138))
        #expect(initial.blurSigma == 6 && initial.scale == SIMD2(1, 1))
        #expect(initial.cornerRadii == (3, 3, 3, 3))
        var update = LayerPropertyUpdate(nodeId: 1)
        update.transform = .scale(0.5, 0.75, 1)
        var change = Transaction(contextId: compositorContextId)
        change.propertyUpdates = [update]
        Self.apply(change, to: &tree)
        let scaled = try quad()
        #expect(scaled.blurSigma == initial.blurSigma)
        #expect(scaled.cornerRadii == initial.cornerRadii)
        #expect(scaled.scale == SIMD2(0.5, 0.75))
        #expect(scaled.shape == PlanRect(x: 61.5, y: 66.75, w: 63, h: 76.5))
        #expect(scaled.dst == PlanRect(x: 52.5, y: 53.25, w: 81, h: 103.5))
        update.bounds = Bounds(w: 100, h: 64)
        change.propertyUpdates = [update]
        Self.apply(change, to: &tree)
        let resized = try quad()
        #expect(resized.shape == PlanRect(x: 61.5, y: 66.75, w: 78, h: 76.5))
        #expect(resized.scale == scaled.scale && resized.blurSigma == scaled.blurSigma)
    }

    /// Without a blur, the shadow's edge is as crisp as any rounded
    /// rectangle's, and it is drawn as one.
    @Test func aShadowWithoutBlurIsItsShape() throws {
        var tree = LayerTree()
        var layer = Self.layer(1, x: 10, y: 10, w: 40, h: 30)
        layer.visualStyle = VisualStyle(
            shadow: LayerShadow(
                offsetX: 2, offsetY: 3, spreadRadius: 1, cornerRadius: 5,
                color: .init(0, 0, 0, 0.5)))
        var create = Transaction(contextId: compositorContextId)
        create.created = [layer]
        create.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        Self.apply(create, to: &tree)
        let plan = PresentationWalk.buildFramePlan(
            tree: tree,
            target: RenderTarget(
                outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 100, height: 100),
                pixelSize: PixelSize(width: 200, height: 200), scale: 2, fractionalScale: 2,
                overlayUsableArea: UsableArea()),
            frame: FrameInfo(outputId: 1))
        let styles = plan.ops.compactMap { op -> VisualStyleQuad? in
            if case .visualStyle(let quad) = op { return quad }
            return nil
        }
        let shape = try #require(styles.first)
        #expect(shape.dst == PlanRect(x: 22, y: 24, w: 84, h: 64))
        #expect(shape.cornerRadii == (12, 12, 12, 12))
        #expect(shape.borderWidths == (0, 0, 0, 0) && shape.backgroundColor.3 == 0.5)
        #expect(plan.counters.shadowQuads == 0)
    }

    /// The middle keeps clear of the blur and the corners, follows the
    /// layer's scale in whole pixels, and is left out where it is small.
    @Test func aLargeShadowsFlatMiddleStaysInsideItsBlur() throws {
        func quad(side: Float, scale: Float) -> ShadowQuad {
            ShadowQuad(
                shape: PlanRect(x: 70.5, y: 80, w: side * scale, h: side * scale),
                cornerRadii: (12, 4, 12, 4), blurSigma: 20, scale: SIMD2(scale, scale),
                color: (0, 0, 0, 0.3))
        }
        #expect(
            quad(side: 1000, scale: 1).flatMiddle
                == RegionRect(x: 163, y: 173, width: 815, height: 814))
        #expect(
            quad(side: 1000, scale: 0.5).flatMiddle
                == RegionRect(x: 117, y: 127, width: 407, height: 406))
        #expect(quad(side: 400, scale: 1).flatMiddle == nil)
        #expect(quad(side: 100, scale: 1).flatMiddle == nil)
    }

    /// A display can blur its materials otherwise from one frame to the next.
    /// That draws each of them again, and nothing beside them.
    @Test @MainActor func anotherStrengthDrawsTheMaterialsAgain() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var glass = Self.layer(1, x: 20, y: 30, w: 40, h: 20)
        glass.backdropAttachment = BackdropAttachment(
            materialRole: .default, blendingMode: .behindWindow, state: .active,
            appearance: .auto, emphasized: false, mask: .none, shape: .rect((0, 0, 40, 20)))
        var label = Self.layer(2, x: 300, y: 300, w: 50, h: 10)
        label.initialContent = .paint(PaintContentHandle(raw: 1))
        var create = Transaction(contextId: compositorContextId)
        create.created = [glass, label]
        create.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 0, index: 1),
        ]
        try store.ingest(create).get()
        // Once shown, neither layer has changed.
        _ = store.publish()
        store.markPresented()
        let scene = try #require(store.publish())
        func plan(_ blur: DualKawase) -> FramePlan {
            PresentationWalk.buildFramePlan(
                tree: scene.tree,
                target: RenderTarget(
                    outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 400, height: 400),
                    pixelSize: PixelSize(width: 800, height: 800), scale: 2, fractionalScale: 2,
                    overlayUsableArea: UsableArea(), materialBlur: blur),
                frame: FrameInfo(outputId: 1, width: 800, height: 800))
        }
        let before = plan(DualKawase(levels: 1, offset: 2))
        let stronger = DualKawase(levels: 2, offset: 1.5)
        let after = plan(stronger)
        #expect(after.placedBackdrops.map(\.filter) == [.material(stronger.scaled(by: 2))])
        let damage = after.damage(since: before.drawn, preservesContents: true)
        #expect(!damage.full)
        #expect(damage.presented == Region(RegionRect(x: 40, y: 60, width: 80, height: 40)))
        let same = plan(stronger).damage(since: after.drawn, preservesContents: true)
        #expect(same.repair.isEmpty && same.presented.isEmpty)
    }

    /// A desktop, and a window over it that casts a shadow and has glass for a
    /// title bar and a popup of glass. The glass shows what lies behind the
    /// window, and the popup the window as well. A window that moves, or
    /// another shadow, thus leaves the kept samples of its glass alone.
    @Test @MainActor func aWindowsGlassLeavesOutItsOwnShadow() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        func fill(_ id: UInt64, x: Float, y: Float, w: Float, h: Float) -> LayerCreated {
            var layer = Self.layer(id, x: x, y: y, w: w, h: h)
            layer.visualStyle = VisualStyle(backgroundColor: .init(0.4, 0.5, 0.6, 0.9))
            return layer
        }
        func glass(_ id: UInt64, x: Float, y: Float, w: Float, h: Float) -> LayerCreated {
            var layer = Self.layer(id, x: x, y: y, w: w, h: h)
            layer.backdropAttachment = BackdropAttachment(
                materialRole: .default, blendingMode: .behindWindow, state: .active,
                appearance: .auto, emphasized: false, mask: .none, shape: .rect((0, 0, w, h)))
            return layer
        }
        func shadow(_ alpha: Float) -> VisualStyle {
            VisualStyle(
                shadow: LayerShadow(
                    offsetX: 0, offsetY: 4, blurRadius: 8, color: .init(0, 0, 0, alpha)))
        }
        var window = Self.layer(2, x: 60, y: 60, w: 120, h: 200)
        window.role = .windowRoot
        window.visualStyle = shadow(0.5)
        var popups = Self.layer(5, x: 0, y: 0, w: 120, h: 200)
        popups.role = .popups
        var create = Transaction(contextId: compositorContextId)
        // The popup hangs out over the shadow, clear of what the title bar
        // filters.
        create.created = [
            fill(1, x: 0, y: 0, w: 400, h: 400), window, fill(3, x: 0, y: 20, w: 120, h: 180),
            glass(4, x: 0, y: 0, w: 120, h: 20), popups, glass(6, x: 10, y: 150, w: 40, h: 80),
        ]
        create.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 0, index: 1),
            LayerInserted(nodeId: 3, parentId: 2, index: 0),
            LayerInserted(nodeId: 4, parentId: 2, index: 1),
            LayerInserted(nodeId: 5, parentId: 2, index: 2),
            LayerInserted(nodeId: 6, parentId: 5, index: 0),
        ]
        try store.ingest(create).get()
        _ = store.publish()
        store.markPresented()
        func plan() throws -> FramePlan {
            PresentationWalk.buildFramePlan(
                tree: try #require(store.publish()).tree,
                target: RenderTarget(
                    outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 400, height: 400),
                    pixelSize: PixelSize(width: 400, height: 400), scale: 1, fractionalScale: 1,
                    overlayUsableArea: UsableArea()),
                frame: FrameInfo(outputId: 1, width: 400, height: 400))
        }
        /// The layers that filter when `next` is drawn over `previous`, which
        /// was drawn whole.
        func filters(_ next: FramePlan, since previous: FramePlan) -> [UInt64] {
            let output = RegionRect(x: 0, y: 0, width: 400, height: 400)
            let damage = next.damage(
                since: previous.drawn, preservesContents: true,
                kept: FrameComposition(previous, output: output, repair: nil).filtered)
            #expect(!damage.full && !damage.repair.isEmpty)
            let composition = FrameComposition(
                next, output: output, repair: damage.repair, usable: damage.usable)
            #expect(composition.violation(in: next) == nil)
            let layers = Dictionary(
                uniqueKeysWithValues: zip(
                    next.resourceSummary.backdrops.map(\.operation),
                    next.placedBackdrops.map(\.id.layer.layer)))
            return composition.passes.compactMap {
                if case .filter(let filtering) = $0 {
                    layers[filtering.material.operation]
                } else {
                    nil
                }
            }
        }
        let first = try plan()
        #expect(first.placedBackdrops.map { $0.window?.layer } == [2, nil])
        // The empty popup container still owns a place in traversal order.
        let shadowOrder = try #require(first.drawn[LayerAppearance(layer: 2)]?.order)
        let popupOrder = try #require(first.drawn[LayerAppearance(layer: 6)]?.order)
        #expect(first.placedBackdrops.map(\.source) == [shadowOrder, popupOrder])

        // The popup alone lies over the shadow.
        var darker = LayerPropertyUpdate(nodeId: 2)
        darker.visualStyle = .set(shadow(0.9))
        var change = Transaction(contextId: compositorContextId)
        change.propertyUpdates = [darker]
        try store.ingest(change).get()
        let shaded = try plan()
        #expect(filters(shaded, since: first) == [6])

        // A title bar that leaves its window for the desktop samples all of
        // what it covers, and nothing it kept.
        var leave = Transaction(contextId: compositorContextId)
        leave.detached = [LayerDetached(nodeId: 4)]
        leave.inserted = [LayerInserted(nodeId: 4, parentId: 0, index: .max)]
        try store.ingest(leave).get()
        let left = try plan()
        #expect(left.placedBackdrops.allSatisfy { $0.window == nil })
        #expect(filters(left, since: shaded).contains(4))
    }

    @Test func walkLayerTreeIntoFramePlan() {
        var tree = LayerTree()
        var transaction = Transaction(contextId: compositorContextId)

        // Root 1: a backdrop-bearing container (200×200), with an external-content
        // child (100×100) that opts into light vibrancy.
        var backdropRoot = Self.layer(1, x: 0, y: 0, w: 200, h: 200)
        backdropRoot.backdropAttachment = BackdropAttachment(
            materialRole: .default, blendingMode: .behindWindow, state: .active,
            appearance: .auto, emphasized: false, mask: .none, shape: .rect((0, 0, 200, 200)))

        var contentChild = Self.layer(2, x: 10, y: 10, w: 100, h: 100)
        contentChild.initialContent = .external(ClientSurfaceID(raw: 5))
        var contentSample = LayerPropertyUpdate(nodeId: 2)
        contentSample.contentSample = ContentSample(
            sourceSurfaceId: 2, srcOrigin: (4, 8), srcSize: (200, 200),
            logicalSize: Bounds(w: 100, h: 100), opaqueFullSurface: true)

        // Root 3: paint content with rounded corners → masked texture quad.
        var painted = Self.layer(3, x: 120, y: 20, w: 80, h: 80)
        painted.initialContent = .paint(PaintContentHandle(raw: 9))
        painted.visualStyle = VisualStyle(
            backgroundColor: .init(0.1, 0.2, 0.3, 0.8),
            borderTop: BorderEdge(width: 1, color: .init(1, 0, 0, 1)),
            borderRight: BorderEdge(width: 2, color: .init(0, 1, 0, 1)),
            borderBottom: BorderEdge(width: 3, color: .init(0, 0, 1, 1)),
            borderLeft: BorderEdge(width: 4, color: .init(1, 1, 0, 1)),
            cornerRadii: (16, 12, 8, 4))

        // Root 4: a shadow decoration, no content.
        var shadowed = Self.layer(4, x: 10, y: 120, w: 60, h: 60)
        shadowed.visualStyle = VisualStyle(
            shadow: LayerShadow(
                offsetX: 0, offsetY: 4, blurRadius: 8, spreadRadius: 0,
                color: .init(0, 0, 0, 0.5)))

        // Root 5: a pure structural container — contributes nothing.
        let structural = Self.layer(5, x: 130, y: 130, w: 50, h: 50)

        // Root 6: a remote-host portal. It targets context 9, whose root has
        // content and itself hosts context 10. Neither context 9 nor 10 is a
        // compositor root; their layers render only through the remote hosts.
        let remoteHost = Self.layer(
            6,
            kind: .remoteHost(ContextID(raw: 9)),
            x: 30,
            y: 40,
            w: 0,
            h: 0)

        var hostedRoot = Self.layer(20, x: 5, y: 5, w: 20, h: 20)
        hostedRoot.initialContent = .external(ClientSurfaceID(raw: 17))
        let nestedHost = Self.layer(
            21,
            kind: .remoteHost(ContextID(raw: 10)),
            x: 40,
            y: 0,
            w: 0,
            h: 0)

        var nestedRoot = Self.layer(30, x: 0, y: 0, w: 10, h: 10)
        nestedRoot.initialContent = .paint(PaintContentHandle(raw: 31))

        transaction.created = [
            backdropRoot,
            contentChild,
            painted,
            shadowed,
            structural,
            remoteHost,
            hostedRoot,
            nestedHost,
            nestedRoot,
        ]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
            LayerInserted(nodeId: 3, parentId: 0, index: 1),
            LayerInserted(nodeId: 4, parentId: 0, index: 2),
            LayerInserted(nodeId: 5, parentId: 0, index: 3),
            LayerInserted(nodeId: 6, parentId: 0, index: 4),
        ]
        transaction.propertyUpdates = [contentSample]
        Self.apply(transaction, to: &tree)

        var hostedTransaction = Transaction(contextId: ContextID(raw: 9))
        hostedTransaction.inserted = [
            LayerInserted(nodeId: 20, parentId: 0, index: 0),
            LayerInserted(nodeId: 21, parentId: 20, index: 0),
        ]
        Self.apply(hostedTransaction, to: &tree)

        var nestedTransaction = Transaction(contextId: ContextID(raw: 10))
        nestedTransaction.inserted = [
            LayerInserted(nodeId: 30, parentId: 0, index: 0)
        ]
        Self.apply(nestedTransaction, to: &tree)

        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 200, height: 200),
            pixelSize: PixelSize(width: 400, height: 400),
            scale: 1, fractionalScale: 2, overlayUsableArea: UsableArea())

        let plan = PresentationWalk.buildFramePlan(
            tree: tree, target: target, frame: FrameInfo(outputId: 1))

        // Backdrop is an inline command at the backdrop layer's exact z position.
        #expect(plan.backdropDrawCount() == 1, "walk-backdrop-count")
        let backdrop = plan.ops.compactMap { op -> ExecSpec? in
            if case .backdrop(let command) = op { return command }
            return nil
        }.first
        #expect(backdrop?.groupId == 1, "walk-backdrop-group")
        #expect(backdrop?.blur == target.materialBlur.scaled(by: 2), "walk-backdrop-blur")

        // Content: four textured quads (external + paint + hosted external +
        // nested hosted paint); the pure container emits nothing and the shadow
        // layer emits no content.
        #expect(plan.counters.textureQuads == 4, "walk-texture-quad-count")
        #expect(plan.counters.shadowQuads == 1, "walk-shadow-quad-count")
        #expect(plan.counters.fillQuads == 1, "walk-visual-style-count")
        #expect(plan.resourceSummary.clientSurfaceIDs == [5, 17])
        #expect(
            plan.resourceSummary.textureReferences.map(\.handle.raw) == [
                5, 9, 17, 31,
            ])
        #expect(
            plan.resourceSummary.paintRequests.map(\.reference.handle.raw) == [
                9, 31,
            ])
        #expect(plan.resourceSummary.backdrops.count == 1)

        // op[0] = external content of layer 2, projected (10,10,100,100)→(20,20,200,200),
        // carrying a foreground-vibrancy reference to the ancestor backdrop group.
        let external = plan.ops.compactMap { op -> TextureQuad? in
            if case .textureQuad(let q) = op, q.layerId == 2 { return q }
            return nil
        }.first
        if let q = external {
            #expect(q.layerId == 2 && q.role == .content, "walk-external-content")
            #expect(q.dst == PlanRect(x: 20, y: 20, w: 200, h: 200), "walk-content-projection")
            #expect(q.src == PlanRect(x: 4, y: 8, w: 200, h: 200), "walk-content-sample")
            #expect(q.opaqueRect == q.dst, "walk-opaque-coverage")
            #expect(q.foregroundVibrancy?.backdropGroupId == 1, "walk-vibrancy-group")
            #expect(q.foregroundVibrancy?.variant == .light, "walk-vibrancy-variant")
            #expect(q.maskRRect == nil, "walk-content-no-mask")
        } else {
            #expect(Bool(false), "walk-op0-texture")
        }

        // op[1] = paint content of layer 3 with a rounded-clip mask (radii × scale).
        let paintedContent = plan.ops.compactMap { op -> TextureQuad? in
            if case .textureQuad(let q) = op, q.layerId == 3 { return q }
            return nil
        }.first
        if let q = paintedContent {
            #expect(q.layerId == 3 && q.role == .paint, "walk-paint-content")
            #expect(q.maskRRect != nil, "walk-paint-mask")
            #expect(
                q.maskRRect?.radii.0 == 32 && q.maskRRect?.radii.3 == 8,
                "walk-paint-mask-radii-scaled")
            #expect(q.foregroundVibrancy == nil, "walk-paint-no-vibrancy")
        } else {
            #expect(Bool(false), "walk-op1-texture")
        }

        let visualStyle = plan.ops.compactMap { op -> VisualStyleQuad? in
            if case .visualStyle(let q) = op { return q }
            return nil
        }.first
        #expect(
            visualStyle?.dst == PlanRect(x: 240, y: 40, w: 160, h: 160),
            "walk-style-projection")
        #expect(
            visualStyle.map { float4Equal($0.borderWidths, (2, 4, 6, 8)) } == true,
            "walk-style-border-widths-scaled")
        #expect(
            visualStyle.map { float4Equal($0.cornerRadii, (32, 24, 16, 8)) } == true,
            "walk-style-radii-scaled")
        #expect(visualStyle?.backgroundColor.3 == 0.8, "walk-style-background")

        // The shadow decoration of layer 4. At 2×, blurRadius 8 →
        // sigma 8 physical pixels, padded by 3σ=24 on every side.
        let shadow = plan.ops.compactMap { op -> ShadowQuad? in
            if case .shadowQuad(let q) = op { return q }
            return nil
        }.first
        if let q = shadow {
            #expect(
                q.dst == PlanRect(x: -4, y: 224, w: 168, h: 168), "walk-shadow-padded-destination")
            #expect(
                q.shape == PlanRect(x: 20, y: 248, w: 120, h: 120), "walk-shadow-shape-inset")
            #expect(q.blurSigma == 8, "walk-shadow-scaled-sigma")
            #expect(q.color.3 == 0.5, "walk-shadow-alpha")
        } else {
            #expect(Bool(false), "walk-op2-shadow")
        }

        let hosted = plan.ops.compactMap { op -> TextureQuad? in
            if case .textureQuad(let q) = op, q.layerId == 20 { return q }
            return nil
        }.first
        #expect(
            hosted?.role == .content && hosted?.texture == PlanTextureHandle(raw: 17),
            "walk-remote-host-content")
        #expect(hosted?.dst == PlanRect(x: 70, y: 90, w: 40, h: 40), "walk-remote-host-projection")

        let nested = plan.ops.compactMap { op -> TextureQuad? in
            if case .textureQuad(let q) = op, q.layerId == 30 { return q }
            return nil
        }.first
        #expect(
            nested?.role == .paint && nested?.texture == PlanTextureHandle(raw: 31),
            "walk-nested-remote-host-content")
        #expect(
            nested?.dst == PlanRect(x: 150, y: 90, w: 20, h: 20),
            "walk-nested-remote-host-projection")
    }

    @Test func presentationSurfaceWalksOnlyItsAssociatedRootContext() throws {
        var tree = LayerTree()
        var first = Self.layer(100, x: 0, y: 0, w: 40, h: 40)
        first.initialContent = .paint(PaintContentHandle(raw: 1000))
        var second = Self.layer(200, x: 0, y: 0, w: 40, h: 40)
        second.initialContent = .paint(PaintContentHandle(raw: 2000))
        var firstTransaction = Transaction(contextId: ContextID(raw: 7))
        firstTransaction.created = [first, second]
        firstTransaction.inserted = [
            LayerInserted(nodeId: 100, parentId: 0, index: 0)
        ]
        Self.apply(firstTransaction, to: &tree)
        var secondTransaction = Transaction(contextId: ContextID(raw: 8))
        secondTransaction.inserted = [
            LayerInserted(nodeId: 200, parentId: 0, index: 0)
        ]
        Self.apply(secondTransaction, to: &tree)

        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 100, height: 100),
            pixelSize: PixelSize(width: 100, height: 100),
            scale: 1,
            fractionalScale: 1,
            overlayUsableArea: UsableArea()
        )
        let plan = PresentationWalk.buildFramePlan(
            tree: tree,
            target: target,
            frame: FrameInfo(outputId: 1),
            rootContexts: [ContextID(raw: 8)]
        )
        let layerIDs = plan.ops.compactMap { operation -> UInt64? in
            guard case .textureQuad(let quad) = operation else { return nil }
            return quad.layerId
        }

        #expect(layerIDs == [200])
    }

    @Test func presentationSurfaceWalksOnlyItsPublishedRootWithinAContext() throws {
        var tree = LayerTree()
        let sceneRoot = Self.layer(50, x: 0, y: 0, w: 100, h: 100)
        var wallpaper = Self.layer(100, x: 0, y: 0, w: 100, h: 100)
        wallpaper.initialContent = .paint(PaintContentHandle(raw: 1000))
        var bar = Self.layer(200, x: 0, y: 0, w: 100, h: 28)
        bar.initialContent = .paint(PaintContentHandle(raw: 2000))
        var transaction = Transaction(contextId: ContextID(raw: 8))
        transaction.created = [sceneRoot, wallpaper, bar]
        transaction.inserted = [
            LayerInserted(nodeId: 50, parentId: 0, index: 0),
            LayerInserted(nodeId: 100, parentId: 50, index: 0),
            LayerInserted(nodeId: 200, parentId: 50, index: 1),
        ]
        Self.apply(transaction, to: &tree)

        let target = RenderTarget(
            outputId: 2,
            logicalRect: LogicalRect(x: 0, y: 0, width: 100, height: 28),
            pixelSize: PixelSize(width: 100, height: 28),
            scale: 1,
            fractionalScale: 1,
            overlayUsableArea: UsableArea())
        let plan = PresentationWalk.buildFramePlan(
            tree: tree,
            target: target,
            frame: FrameInfo(outputId: 2),
            rootContexts: [ContextID(raw: 8)],
            rootLayerIDs: [200])
        let layerIDs = plan.ops.compactMap { operation -> UInt64? in
            guard case .textureQuad(let quad) = operation else { return nil }
            return quad.layerId
        }

        #expect(layerIDs == [200])
    }
}
