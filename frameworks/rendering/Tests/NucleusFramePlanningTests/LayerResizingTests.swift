import NucleusRenderModel
import NucleusComposition
import NucleusPresentation
import NucleusWindowing
import Testing

@testable import NucleusFramePlanning

/// Layers that follow their parent: the presentation walk resolves a layer's
/// resizing from its parent's presented bounds at every frame, so a window
/// whose root alone springs keeps its viewport, titlebar, controls, and
/// scaled content on the root's frame through the whole motion.
@MainActor
@Suite struct LayerResizingTests {
    /// The window: a root and, inside it, a content viewport with fixed chrome
    /// insets and a flexible size, a titlebar along the top inset, a control
    /// pinned to the top-right corner, and a client buffer that scales to
    /// the viewport. Every child is authored against the root's model frame.
    private enum Node {
        static let root: UInt64 = 1
        static let viewport: UInt64 = 2
        static let buffer: UInt64 = 3
        static let titlebar: UInt64 = 4
        static let control: UInt64 = 5
    }

    private static let titlebarHeight: Float = 30
    private static let inset: Float = 4
    private static let control: Float = 20

    private struct Rect: Equatable, CustomStringConvertible {
        var x: Float, y: Float, w: Float, h: Float
        var description: String { "(\(x), \(y), \(w)×\(h))" }

        func isClose(to other: Rect, within tolerance: Float = 1e-2) -> Bool {
            abs(x - other.x) <= tolerance && abs(y - other.y) <= tolerance
                && abs(w - other.w) <= tolerance && abs(h - other.h) <= tolerance
        }
    }

    /// Each child's frame, resolved by hand from the root's frame.
    private static func expected(root r: Rect) -> [UInt64: Rect] {
        let viewport = Rect(
            x: r.x + inset, y: r.y + titlebarHeight, w: r.w - 2 * inset,
            h: r.h - titlebarHeight - inset)
        return [
            Node.viewport: viewport,
            Node.buffer: viewport,
            Node.titlebar: Rect(x: r.x, y: r.y, w: r.w, h: titlebarHeight),
            Node.control: Rect(x: r.x + r.w - control - 10, y: r.y + 5, w: control, h: control),
        ]
    }

    private static func created(
        _ node: UInt64, _ rect: Rect, surface: UInt32
    ) -> LayerCreated {
        var layer = LayerCreated(
            nodeId: node, kind: .container, position: Point2D(x: rect.x, y: rect.y),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: rect.w, h: rect.h))
        layer.initialContent = .external(ClientSurfaceID(raw: surface))
        return layer
    }

    private static func resizing(_ node: UInt64, _ resizing: LayerResizing) -> LayerPropertyUpdate {
        var update = LayerPropertyUpdate(nodeId: node)
        update.resizing = resizing
        return update
    }

    /// Children's model frames, relative to a root of size `size`.
    private static func children(of size: Rect) -> [UInt64: Rect] {
        let local = Rect(x: 0, y: 0, w: size.w, h: size.h)
        var frames = expected(root: local)
        // The buffer lives in the viewport's coordinates, at the size the
        // client last drew: deliberately not the viewport's.
        frames[Node.buffer] = Rect(x: 0, y: 0, w: 300, h: 200)
        return frames
    }

    private func store(root: Rect) -> RetainedTreeStore {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var transaction = Transaction(contextId: compositorContextId)
        let frames = Self.children(of: root)
        transaction.created = [
            Self.created(Node.root, root, surface: 10),
            Self.created(Node.viewport, frames[Node.viewport]!, surface: 20),
            Self.created(Node.buffer, frames[Node.buffer]!, surface: 30),
            Self.created(Node.titlebar, frames[Node.titlebar]!, surface: 40),
            Self.created(Node.control, frames[Node.control]!, surface: 50),
        ]
        transaction.inserted = [
            LayerInserted(nodeId: Node.root, parentId: 0, index: 0),
            LayerInserted(nodeId: Node.viewport, parentId: Node.root, index: 0),
            LayerInserted(nodeId: Node.buffer, parentId: Node.viewport, index: 0),
            LayerInserted(nodeId: Node.titlebar, parentId: Node.root, index: 1),
            LayerInserted(nodeId: Node.control, parentId: Node.titlebar, index: 0),
        ]
        transaction.propertyUpdates = [
            Self.resizing(Node.viewport, .autoresizing([.flexibleWidth, .flexibleHeight])),
            Self.resizing(Node.buffer, .scalesToFill),
            Self.resizing(Node.titlebar, .autoresizing(.flexibleWidth)),
            Self.resizing(Node.control, .autoresizing(.flexibleLeftMargin)),
        ]
        store.ingest(transaction)
        store.markPresented()
        return store
    }

    /// Move the root's model to `to` and spring its frame there from what it
    /// presents now; the children's model frames follow the new size, as a
    /// producer authors them.
    private func spring(_ store: RetainedTreeStore, id: UInt64, to target: Rect) {
        let presented = presentedRoot(store)
        let from = Frame(
            left: presented.x, top: presented.y, right: presented.x + presented.w,
            bottom: presented.y + presented.h)
        var transaction = Transaction(contextId: compositorContextId)
        var root = LayerPropertyUpdate(nodeId: Node.root)
        root.position = Point2D(x: target.x, y: target.y)
        root.bounds = Bounds(w: target.w, h: target.h)
        transaction.propertyUpdates.append(root)
        for (node, frame) in Self.children(of: target) {
            var update = LayerPropertyUpdate(nodeId: node)
            update.position = Point2D(x: frame.x, y: frame.y)
            update.bounds = Bounds(w: frame.w, h: frame.h)
            transaction.propertyUpdates.append(update)
        }
        store.ingest(transaction)
        store.addAnimation(
            layerId: Node.root,
            AnimationRecord(
                id: AnimationID(raw: id), layerId: Node.root,
                animation: .springFrame(
                    SpringFrameAnimation(
                        keyPath: .frame, fromValue: from,
                        toValue: Frame(
                            left: target.x, top: target.y, right: target.x + target.w,
                            bottom: target.y + target.h))),
                beginTimePending: true))
    }

    private func presentedRoot(_ store: RetainedTreeStore) -> Rect {
        guard case .frame(let frame) = store.presentationValue(layerID: Node.root, keyPath: .frame)
        else { return Rect(x: .nan, y: .nan, w: .nan, h: .nan) }
        return Rect(
            x: frame.left, y: frame.top, w: frame.right - frame.left, h: frame.bottom - frame.top)
    }

    /// Each content layer's destination in one frame of `store`.
    private func drawn(_ store: RetainedTreeStore) -> [UInt64: Rect] {
        let target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: 1, logicalRect: GlobalLogicalRect(x: 0, y: 0, width: 2000, height: 1500),
                pixelSize: OutputPixelSize(width: 2000, height: 1500), fractionalScale: 1))
        let plan = PresentationWalk.buildFramePlan(
            tree: store.snapshot(), target: target,
            frame: FrameInfo(outputId: 1, width: 2000, height: 1500, scale: 1))
        var rects: [UInt64: Rect] = [:]
        for case .textureQuad(let quad) in plan.ops {
            rects[quad.layerId] = Rect(x: quad.dst.x, y: quad.dst.y, w: quad.dst.w, h: quad.dst.h)
        }
        return rects
    }

    private func ns(_ seconds: Double) -> UInt64 { UInt64(seconds * 1_000_000_000) }

    /// Check every child against the root's presented frame; returns how
    /// many frames were checked while the root was between its ends.
    private func expectChildrenFollow(
        _ store: RetainedTreeStore, from start: Double, through end: Double
    ) -> Int {
        var moving = 0
        var t = start
        while t <= end {
            store.evaluateAnimations(atPresentationNs: ns(t))
            let root = presentedRoot(store)
            let drawn = drawn(store)
            for (node, expected) in Self.expected(root: root) {
                let actual = drawn[node]
                #expect(
                    actual?.isClose(to: expected) == true,
                    "layer \(node) at \(t): drew \(actual.map(\.description) ?? "nothing"), root \(root), expected \(expected)"
                )
            }
            if store.hasActiveAnimations { moving += 1 }
            t += 1.0 / 120
        }
        return moving
    }

    @Test func everyChildStaysOnTheRootsFrameThroughASpring() {
        let start = Rect(x: 100, y: 80, w: 800, h: 600)
        let store = store(root: start)
        #expect(
            drawn(store)[Node.buffer]?.isClose(to: Self.expected(root: start)[Node.buffer]!) == true
        )

        spring(store, id: 1, to: Rect(x: 1000, y: 80, w: 600, h: 1200))
        let moving = expectChildrenFollow(store, from: 1.0, through: 2.0)
        #expect(moving > 20, "the root sprang over many frames")
        #expect(!store.hasActiveAnimations, "and settled")
    }

    @Test func aRetargetedSpringCarriesTheChildrenFromWhereTheyAre() {
        let store = store(root: Rect(x: 100, y: 80, w: 800, h: 600))
        spring(store, id: 1, to: Rect(x: 1000, y: 80, w: 600, h: 1200))
        _ = expectChildrenFollow(store, from: 1.0, through: 1.0 + 6.0 / 120)
        spring(store, id: 2, to: Rect(x: 0, y: 0, w: 1000, h: 750))
        let moving = expectChildrenFollow(store, from: 1.0 + 7.0 / 120, through: 2.5)
        #expect(moving > 20)
        #expect(!store.hasActiveAnimations)
    }

    @Test func aBufferOfAnotherSizeFillsTheViewportAtRest() {
        let root = Rect(x: 100, y: 80, w: 800, h: 600)
        let store = store(root: root)
        let viewport = Self.expected(root: root)[Node.viewport]!
        // The client's buffer is 300×200; it stretches to the viewport until
        // the client draws at the viewport's size, and then draws unscaled.
        #expect(drawn(store)[Node.buffer]?.isClose(to: viewport) == true)
        var transaction = Transaction(contextId: compositorContextId)
        var update = LayerPropertyUpdate(nodeId: Node.buffer)
        update.bounds = Bounds(w: viewport.w, h: viewport.h)
        transaction.propertyUpdates.append(update)
        store.ingest(transaction)
        #expect(drawn(store)[Node.buffer]?.isClose(to: viewport) == true)
    }

    @Test func aRootKeepsItsOwnGeometryWhateverItsResizing() {
        let root = Rect(x: 100, y: 80, w: 800, h: 600)
        let store = store(root: root)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates.append(Self.resizing(Node.root, .scalesToFill))
        store.ingest(transaction)
        #expect(drawn(store)[Node.root] == root)
    }
}
