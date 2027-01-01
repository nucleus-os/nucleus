import BitmeadowGraphics
@testable import RenderModel
import Testing

/// Where layers at rest lie on a fractional output's pixels.
@Suite struct PixelAlignmentTests {
    static let scales = [1, 1.25, 160.0 / 120, 1.5, 1.75, 2]
    static let side = 401.0

    /// A layer, inside the one named `parent`, or a root.
    struct Item {
        var parent: UInt64 = 0
        var x: Float
        var y: Float = 0
        var w: Float
        var h: Float = 20
        var border: Float = 0
        var framesClient = false
    }

    /// Builds the layers, numbered from 1.
    static func tree(_ items: [Item]) -> LayerTree {
        var tree = LayerTree()
        var transaction = Transaction(contextId: compositorContextId)
        for (index, item) in items.enumerated() {
            let id = UInt64(index + 1)
            var layer = PresentationWalkTests.layer(id, x: item.x, y: item.y, w: item.w, h: item.h)
            let edge = BorderEdge(width: item.border, color: .init(1, 1, 1, 1))
            layer.visualStyle = VisualStyle(
                // Translucent, so nothing is left out for being covered.
                backgroundColor: .init(1, 0, 0, 0.5), borderTop: edge,
                borderRight: edge, borderBottom: edge, borderLeft: edge)
            transaction.created.append(layer)
            transaction.inserted.append(
                LayerInserted(nodeId: id, parentId: item.parent, index: .max))
            var update = LayerPropertyUpdate(nodeId: id)
            update.framesClient = item.framesClient
            transaction.propertyUpdates.append(update)
        }
        PresentationWalkTests.apply(transaction, to: &tree)
        return tree
    }

    static func styles(_ tree: LayerTree, scale: Double) -> [VisualStyleQuad] {
        let pixels = UInt32((side * scale).rounded(.up))
        let target = RenderTarget(
            outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: side, height: side),
            pixelSize: PixelSize(width: pixels, height: pixels), scale: 1,
            fractionalScale: scale, overlayUsableArea: UsableArea())
        return PresentationWalk.buildFramePlan(
            tree: tree, target: target, frame: FrameInfo(outputId: 1)
        ).ops.compactMap { if case .visualStyle(let quad) = $0 { quad } else { nil } }
    }

    static func isWhole(_ value: Float) -> Bool { abs(value - value.rounded()) < 1 / 64 }

    /// Two columns that divide a row at a fraction, inside containers that lie
    /// at fractions themselves, cover it exactly.
    @Test(arguments: scales)
    func nestedSiblingsMeetAndFillTheirContainer(scale: Double) throws {
        let quads = Self.styles(
            Self.tree([
                Item(x: 10.3, y: 7.7, w: 200.2, h: 60.6),
                Item(parent: 1, x: 5.4, y: 3.3, w: 100.4, h: 40.4),
                Item(parent: 2, x: 0, w: 33.4, h: 40.4),
                Item(parent: 2, x: 33.4, w: 67, h: 40.4),
            ]), scale: scale)
        try #require(quads.count == 4)
        for quad in quads {
            #expect(
                Self.isWhole(quad.dst.x) && Self.isWhole(quad.dst.y)
                    && Self.isWhole(quad.dst.w) && Self.isWhole(quad.dst.h), "\(quad.dst)")
        }
        let (row, first, second) = (quads[1].dst, quads[2].dst, quads[3].dst)
        #expect(first.x == row.x && first.y == row.y && first.h == row.h)
        #expect(abs(first.x + first.w - second.x) < 1 / 64)
        #expect(abs(second.x + second.w - row.x - row.w) < 1 / 64)
        // Each edge is the pixel nearest where it was authored.
        let exact = Float((10.3 + 5.4 + 33.4) * scale)
        #expect(abs(second.x - exact) <= 0.51)
    }

    /// One-point rules between rows are as thick wherever they fall, also left
    /// of the output's edge, and nothing covers a part of one.
    @Test(arguments: scales)
    func rulesAreAsThickWhereverTheyFall(scale: Double) throws {
        var items: [Item] = []
        for index in 0..<12 {
            let y = Float(index) * 21.3 - 30.7
            items.append(Item(x: 0, y: y, w: 100, h: 20.3))
            items.append(Item(x: 0, y: y + 20.3, w: 100, h: 1))
        }
        let quads = Self.styles(Self.tree(items), scale: scale)
        let thickness = Float(max(scale.rounded(), 1))
        var rules = 0
        for (above, rule) in zip(quads, quads.dropFirst()) where rule.dst.h < above.dst.h / 2 {
            guard rule.dst.y >= 0 else { continue }
            rules += 1
            #expect(abs(rule.dst.h - thickness) < 1 / 64)
            #expect(Self.isWhole(rule.dst.y))
        }
        #expect(rules >= 10)
        for (rule, below) in zip(quads, quads.dropFirst()) where rule.dst.h < below.dst.h / 2 {
            #expect(abs(rule.dst.y + rule.dst.h - below.dst.y) < 1 / 64)
        }
    }

    /// A border has whole pixels, and at least one, also while its layer turns.
    @Test func bordersHaveWholePixels() throws {
        for (scale, one, thin) in [
            (1.0, Float(1), Float(1)), (1.25, 1, 1), (1.5, 2, 1), (1.75, 2, 1), (2, 2, 1),
        ] {
            let quads = Self.styles(
                Self.tree([
                    Item(x: 3.3, w: 50, border: 1), Item(x: 60.1, w: 50, border: 0.25),
                    Item(x: 120, w: 50),
                ]), scale: scale)
            try #require(quads.count == 3)
            #expect(quads[0].borderWidths.0 == one && quads[0].borderWidths.3 == one)
            #expect(quads[1].borderWidths.0 == thin)
            #expect(quads[2].borderWidths.0 == 0)
        }
    }

    /// A window keeps its size and its contents' pixels as it moves, because
    /// the client drew them for its size alone.
    @Test(arguments: scales)
    func aMovingWindowRoundsNothingAnew(scale: Double) throws {
        var shapes: Set<[Float]> = []
        for step in 0..<20 {
            let x = 11 + Float(step) * 0.17
            let quads = Self.styles(
                Self.tree([
                    Item(x: x, y: 9.3, w: 100.4, h: 80.4, framesClient: true),
                    Item(parent: 1, x: 10.6, y: 4.2, w: 30.4, h: 20.2),
                ]), scale: scale)
            try #require(quads.count == 2)
            let (window, view) = (quads[0].dst, quads[1].dst)
            #expect(Self.isWhole(window.x) && Self.isWhole(view.x))
            shapes.insert(
                [window.w, window.h, view.x - window.x, view.w].map { $0.rounded() })
        }
        #expect(shapes.count == 1, "\(shapes)")
    }

    /// A layer in motion lies exactly where it is, also inside a container that
    /// was rounded, and comes to rest within a pixel of there.
    @Test(arguments: scales)
    func aLayerLandsWithinAPixelOfItsLastMovingFrame(scale: Double) throws {
        let target = RenderTarget(
            outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 200, height: 200),
            pixelSize: PixelSize(width: 400, height: 400), scale: 1, fractionalScale: scale,
            overlayUsableArea: UsableArea())
        let grid = PixelGrid(target)
        func input(_ x: Float, in parent: LayerInput?, atRest: Bool) throws -> LayerInput {
            var layer = Layer(id: 1, kind: .container)
            layer.model.properties.position = Point2D(x: x, y: x / 3)
            layer.model.properties.anchorPoint = Point2D(x: 0, y: 0)
            layer.model.properties.bounds = Bounds(w: 40.4, h: 30.3)
            return try #require(
                lowerLayerInput(
                    layerId: 1, model: layer.model.properties, presentation: layer.presentation,
                    content: layer.content, parentMatrix: parent?.worldMatrix ?? .identity,
                    parentOpacity: 1, parentClip: .none, parentFrame: nil, layerOpacity: 1,
                    grid: grid, origin: parent?.origin, atRest: atRest))
        }
        for step in 0..<30 {
            let x = Float(step) * 0.37
            let container = try input(20.45, in: nil, atRest: true)
            let moving = try input(x, in: container, atRest: false)
            let resting = try input(x, in: container, atRest: true)
            #expect(abs(moving.worldMatrix.c3.x - (20.45 + x)) < 1e-3)
            #expect(moving.bounds == Bounds(w: 40.4, h: 30.3))
            let pixel = Float(1 / scale)
            #expect(abs(moving.worldMatrix.c3.x - resting.worldMatrix.c3.x) <= pixel * 0.51)
            #expect(abs(moving.bounds.w - resting.bounds.w) <= pixel * 1.01)
        }
    }

    /// Equal insets from a painting's opposite edges are equal in pixels, and
    /// rules keep to whole pixels inside it.
    @Test(arguments: scales)
    func aPaintingsLinesLieOnItsPixels(scale: Double) throws {
        let length: Float = 100.4
        let pixels = Int32((Double(length) * scale).rounded())
        let edges = try #require(
            PaintEdges(
                of: .init(commands: [], width: length, height: length), width: pixels,
                height: pixels, scale: scale))
        let axis = try #require(edges.local(to: nil)).x
        let outline = axis.nearest(PaintEdges.Span(start: 1, length: length - 2))
        let near = outline.start * Float(scale)
        let far = Float(pixels) - outline.end * Float(scale)
        #expect(Self.isWhole(near) && near >= 1)
        #expect(abs(near - far) < 1 / 64)
        for start in stride(from: Float(0), through: length - 1, by: 3.3) {
            let rule = axis.rule(PaintEdges.Span(start: start, length: 1))
            #expect(abs(rule.length * Float(scale) - Float(scale.rounded())) < 1 / 64)
            #expect(Self.isWhole(rule.start * Float(scale)))
            #expect(rule.start >= 0 && rule.end * Float(scale) <= Float(pixels) + 1 / 64)
        }
        let last = axis.rule(PaintEdges.Span(start: length - 1, length: 1))
        #expect(abs(last.end * Float(scale) - Float(pixels)) < 1 / 64)
        #expect(edges.local(to: PaintTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)) == nil)
    }

    /// What lies under an opaque painting is left out, so its color has to
    /// reach all of the pixels the painting is shown over.
    @Test(arguments: scales)
    func anOpaquePaintingCoversAllOfItsPixels(scale: Double) throws {
        let origin: Float = 7
        for length in [Float(1), 1.2, 64, 100.2, 100.4, 100.6] {
            func rect(_ start: Float, _ end: Float, _ factor: Float = 1, by offset: Float = 0)
                -> PaintCommand
            {
                PaintCommand(
                    kind: .rect, x: start, y: start, w: end - start, h: end - start,
                    color: Color(r: 0, g: 0, b: 1, a: 1),
                    transform: PaintTransform(
                        a: factor, b: 0, c: 0, d: factor, tx: offset, ty: offset))
            }
            let filling = [
                rect(0, length), rect(-3, length), rect(0, length / 4, 4),
                rect(0, length * 4, 0.25), rect(3, length + 3, by: -3),
            ]
            let others = [
                rect(0, length + 0.2), rect(0, length - 0.2), rect(0.2, length),
                rect(0, length, -1, by: length), rect(0, length * 4 + 0.1, 0.25),
            ]
            for (index, command) in (filling + others).enumerated() {
                let content = PaintContentStore.Content(
                    commands: [command], width: length, height: length)
                // One no thicker than a point is a line, with a thickness of
                // its own.
                let fills = index < filling.count && (length > 1 || index == 1)
                #expect(content.isOpaque == fills, "rectangle \(index) over \(length)")
                guard content.isOpaque else { continue }
                // As it is, and stretched over more pixels.
                let nearest = Float((Double(length) * scale).rounded())
                for side in [nearest, nearest + 5] {
                    let placement = PaintPlacement(
                        of: content, over: PlanRect(x: origin, y: origin, w: side, h: side),
                        scale: scale)
                    var drawn = command
                    try #require(placement.edges?.local(to: command.transform)).align(&drawn)
                    let t = try #require(command.transform)
                    let start = (drawn.x * t.a + t.tx) * placement.scaleX
                    let end = ((drawn.x + drawn.w) * t.a + t.tx) * placement.scaleX
                    #expect(
                        start <= 0 && end >= side - 1 / 1024, "rectangle \(index) over \(length)")
                    #expect(placement.area.x == origin && placement.area.w == side)
                }
            }
        }
    }
}
