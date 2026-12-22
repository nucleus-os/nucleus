import NucleusGraphics
import RenderModel
import Testing

@testable import FramePlanning

/// Repairing what a frame's damage names shows what drawing all of it would.
@MainActor
@Suite struct DamageCoverageTests {
    private let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
    private let target = RenderTargetAssembly.make(
        .init(
            outputId: 1, logicalRect: .init(width: 200, height: 200),
            pixelSize: .init(width: 200, height: 200), fractionalScale: 1))

    private func add(
        _ id: UInt64, to parent: UInt64 = 0, x: Float, y: Float, w: Float, h: Float,
        color: Color? = nil, blurred: Bool = false, clips: Bool = false
    ) throws {
        var transaction = Transaction(contextId: compositorContextId)
        var layer = LayerCreated(
            nodeId: id, kind: .container, position: Point2D(x: x, y: y),
            anchorPoint: Point2D(), bounds: Bounds(w: w, h: h))
        if blurred {
            layer.backdropAttachment = BackdropAttachment(
                materialRole: .default, blendingMode: .behindWindow, state: .active,
                appearance: .auto, emphasized: false, mask: .none, shape: .rect((0, 0, w, h)))
        }
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: id, parentId: parent, index: .max)]
        var style = LayerPropertyUpdate(nodeId: id)
        style.backgroundColor = color
        if clips {
            style.clip = RenderClip(
                rect: (0, 0, w, h), radii: (0, 0, 0, 0), antiAlias: false, transform: .identity)
        }
        transaction.propertyUpdates = [style]
        try store.ingest(transaction).get()
    }

    private func move(_ id: UInt64, x: Float, y: Float) throws {
        var transaction = Transaction(contextId: compositorContextId)
        var update = LayerPropertyUpdate(nodeId: id)
        update.position = Point2D(x: x, y: y)
        transaction.propertyUpdates = [update]
        try store.ingest(transaction).get()
    }

    private func plan() throws -> FramePlan {
        let snapshot = try #require(store.publish())
        store.markPresented()
        return PresentationWalk.buildFramePlan(
            tree: snapshot.tree, target: target, frame: FrameInfo(outputId: 1))
    }

    /// Whether `damage` repairs every pixel of the rectangle.
    private func repairs(_ damage: FrameDamage, _ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32)
        -> Bool
    {
        damage.repair.contains(RegionRect(x: x, y: y, width: w, height: h))
    }

    /// The change reaches the second blur only through the first.
    @Test func aChangeUnderOneBlurRepairsTheBlurOverIt() throws {
        try add(1, x: 0, y: 0, w: 20, h: 20, color: Color(r: 1, g: 0, b: 0, a: 1))
        try add(2, x: 10, y: 10, w: 60, h: 60, blurred: true)
        try add(3, x: 50, y: 50, w: 60, h: 60, blurred: true)
        let before = try plan()
        try move(1, x: 2, y: 0)
        let damage = try plan().damage(since: before.drawn, preservesContents: true)
        #expect(repairs(damage, 10, 10, 60, 60))
        #expect(repairs(damage, 50, 50, 60, 60))
    }

    @Test func everyBlurOverAChangeIsRepaired() throws {
        try add(1, x: 0, y: 0, w: 200, h: 4, color: Color(r: 1, g: 0, b: 0, a: 1))
        for index in 0..<70 {
            try add(UInt64(10 + index), x: Float(index * 2), y: 2, w: 1, h: 20, blurred: true)
        }
        let before = try plan()
        try move(1, x: 0, y: 1)
        let damage = try plan().damage(since: before.drawn, preservesContents: true)
        #expect(repairs(damage, 138, 2, 1, 20))
    }

    /// Painted content is moved by its parent and fills the same clip before
    /// and after, showing another part of itself.
    @Test func contentMovedBehindItsClipIsRepaired() throws {
        try add(1, x: 0, y: 0, w: 100, h: 100, clips: true)
        try add(2, to: 1, x: 40, y: 40, w: 4, h: 4)
        try add(3, to: 2, x: -100, y: -100, w: 300, h: 300)
        var painted = Transaction(contextId: compositorContextId)
        var content = LayerPropertyUpdate(nodeId: 3)
        content.content = .paint(PaintContentHandle(raw: 9))
        painted.propertyUpdates = [content]
        try store.ingest(painted).get()
        let before = try plan()
        try move(2, x: 60, y: 60)
        let damage = try plan().damage(since: before.drawn, preservesContents: true)
        #expect(repairs(damage, 0, 0, 100, 100))
        // Still, it changes nothing.
        let after = try plan()
        #expect(try plan().damage(since: after.drawn, preservesContents: true).repair.isEmpty)
    }
}
