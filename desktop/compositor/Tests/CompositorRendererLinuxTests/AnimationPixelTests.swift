import FramePlanning
import Glibc
import RenderModel
import Testing
import VulkanC

/// An animated frame shows what a still scene made at the animation's evaluated
/// values shows.
@MainActor
@Suite struct AnimationPixelTests {
    private static let clipRadius: Float = 12
    private static let height: Float = 120
    private static let surface = RepairPixelTests.client
    private static let titlebarSurface: UInt32 = 6
    private static let side = 400

    /// When a motion is looked at, in nanoseconds since it began.
    private static let elapsed: UInt64 = 60_000_000

    /// Any mask with these corners, which a layer keeps as it changes size.
    private static func clip(_ width: Float, _ height: Float) -> RenderClip {
        RenderClip(
            rect: (0, 0, width, height),
            radii: (clipRadius, clipRadius, clipRadius, clipRadius),
            antiAlias: true, transform: .identity)
    }

    /// The spring the compositor's window motion uses, critically damped.
    private static func spring(
        _ id: UInt64, _ keyPath: RenderAnimationKeyPath, from: Float, to: Float
    ) -> AnimationRecord {
        AnimationRecord(
            id: AnimationID(raw: id), layerId: 1,
            animation: .spring(
                SpringAnimation(
                    keyPath: keyPath, fromValue: from, toValue: to,
                    mass: 1, stiffness: 676, damping: 52)),
            beginTimePending: true)
    }

    /// Animates its layer for a second without taking it from `x`.
    private static func stay(at x: Float) -> AnimationRecord {
        AnimationRecord(
            id: AnimationID(raw: 1), layerId: 1,
            animation: .basic(
                BasicAnimation(keyPath: .positionX, fromValue: x, toValue: x, duration: 1)),
            beginTimePending: true)
    }

    /// Where that spring is, from rest, in closed form.
    private static func value(from: Float, to: Float) -> Float {
        let omega = 26.0
        let time = Double(elapsed) / 1e9
        return to + (from - to) * Float((1 + omega * time) * exp(-omega * time))
    }

    /// The pixels `scene` shows of `buffers` once `animations` have run a while,
    /// and the frame its first layer has by then.
    private static func show(
        _ scene: Transaction, of buffers: [UInt32: [UInt8]], moving animations: [AnimationRecord]
    ) throws -> (pixels: [UInt8], frame: Frame) {
        var shown: (pixels: [UInt8], frame: Frame)?
        try withNativeFrames(scene, side: UInt32(side)) { frames in
            for (id, pixels) in buffers {
                frames.inputs.images[
                    .texture(.init(role: .content, handle: .init(raw: UInt64(id))))] =
                    try frames.composer.makeImage(
                        width: 16, height: 16, format: VK_FORMAT_R8G8B8A8_UNORM, pixels: pixels)
            }
            for animation in animations { frames.store.addAnimation(layerId: 1, animation) }
            let start: UInt64 = 10_000_000_000
            frames.store.evaluateAnimations(atPresentationNs: start)
            frames.store.evaluateAnimations(atPresentationNs: start + elapsed)
            try frames.edit(Transaction(contextId: compositorContextId))
            // Something that moves is not aligned to the output's pixels.
            try requireTrue(frames.snapshot.isAnimating, "nothing moves")
            guard
                case .frame(let frame) = frames.store.presentationValue(
                    layerID: 1, keyPath: .frame)
            else { throw VulkanLaneTestFailure.requirement("the layer presents no frame") }
            shown = (try frames.show(), frame)
        }
        return try requireValue(shown, "nothing was shown")
    }

    /// 16 pixels square, each `color` of its column.
    private static func buffer(_ color: (Int) -> [UInt8]) -> [UInt8] {
        (0..<256).flatMap { color($0 % 16) }
    }

    private static func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        let at = (y * side + x) * 4
        return Array(pixels[at..<(at + 4)])
    }

    private static func expectSame(_ one: [UInt8], _ other: [UInt8]) {
        let differing = zip(one, other).filter { abs(Int($0) - Int($1)) > 1 }
        #expect(one.count == other.count && differing.isEmpty, "\(differing.count) channels differ")
    }

    /// A container at (`x`, 40) sized `width` × 120 with a rounded clip, over a
    /// client surface larger than any frame it takes — a window's content
    /// viewport over its backing.
    private static func scene(x: Float, width: Float) -> Transaction {
        var container = FrameDriverTests.layer(1, x: x, y: 40, w: width, h: height)
        container.clip = clip(width, height)
        var content = FrameDriverTests.layer(2, x: 0, y: 0, w: 400, h: 400)
        content.initialContent = .external(ClientSurfaceID(raw: surface))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [container, content]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        // The surface's committed buffer, as the scene author publishes it.
        var sample = LayerPropertyUpdate(nodeId: 2)
        sample.contentSample = ContentSample(
            sourceSurfaceId: UInt64(surface), srcSize: (16, 16),
            logicalSize: Bounds(w: 400, h: 400), opaqueFullSurface: true)
        transaction.propertyUpdates = [sample]
        return transaction
    }

    /// The scene is the shape of a window motion: a container whose position
    /// and bounds spring while its rounded clip follows the presented bounds
    /// with its radius in points, clipping a client surface.
    @Test func gpuHeadless_anAnimatedFrameRendersItsEvaluatedValues() throws {
        let x = Self.value(from: 0, to: 140)
        let width = Self.value(from: 80, to: 200)
        // The motion is mid-flight: it has left the start and not reached the end.
        #expect(x > 10 && x < 130 && width > 90 && width < 190)

        let buffers = [Self.surface: Self.buffer { _ in [230, 50, 0, 255] }]
        let animated = try Self.show(
            Self.scene(x: 140, width: 200), of: buffers,
            moving: [
                Self.spring(1, .positionX, from: 0, to: 140),
                Self.spring(2, .boundsWidth, from: 80, to: 200),
            ]
        ).pixels
        let still = try Self.show(
            Self.scene(x: x, width: width), of: buffers,
            moving: [Self.stay(at: x)]
        ).pixels
        Self.expectSame(animated, still)

        // The frame shows the clipped surface, and the rounded clip cuts its
        // corner: a radius of 12 pixels leaves (2, 2) inside it outside.
        #expect(Self.pixel(animated, Int(x + width / 2), 100)[0] > 200)
        let near = Int(x.rounded(.up)) + 2
        let corner = Self.pixel(animated, near, 42)
        let edge = Self.pixel(animated, near, 100)
        #expect(corner[0] < 40 && edge[0] > 200, "corner \(corner) edge \(edge)")
    }

    /// A window whose root alone springs: a content viewport that autoresizes
    /// inside chrome insets and clips with rounded corners, a client buffer
    /// of another size that scales to the viewport, and a titlebar that
    /// autoresizes along the top. Every child is authored against the root's
    /// model frame.
    private static func window(_ frame: (x: Float, w: Float), resolved: Bool) -> Transaction {
        let rootHeight: Float = 160
        let viewport = (w: frame.w - 8, h: rootHeight - 28)
        let root = FrameDriverTests.layer(1, x: frame.x, y: 20, w: frame.w, h: rootHeight)
        var content = FrameDriverTests.layer(2, x: 4, y: 24, w: viewport.w, h: viewport.h)
        content.clip = clip(viewport.w, viewport.h)
        // The still scene draws the buffer at the viewport's size; the
        // animated one keeps the client's 300 × 200 and scales it.
        let buffer = resolved ? Bounds(w: viewport.w, h: viewport.h) : Bounds(w: 300, h: 200)
        var backing = FrameDriverTests.layer(3, x: 0, y: 0, w: buffer.w, h: buffer.h)
        backing.initialContent = .external(ClientSurfaceID(raw: surface))
        var titlebar = FrameDriverTests.layer(4, x: 0, y: 0, w: frame.w, h: 24)
        titlebar.initialContent = .external(ClientSurfaceID(raw: titlebarSurface))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [root, content, backing, titlebar]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
            LayerInserted(nodeId: 3, parentId: 2, index: 0),
            LayerInserted(nodeId: 4, parentId: 1, index: 1),
        ]
        var sample = LayerPropertyUpdate(nodeId: 3)
        sample.contentSample = ContentSample(
            sourceSurfaceId: UInt64(surface), srcSize: (16, 16), logicalSize: buffer,
            opaqueFullSurface: true)
        var titlebarSample = LayerPropertyUpdate(nodeId: 4)
        titlebarSample.contentSample = ContentSample(
            sourceSurfaceId: UInt64(titlebarSurface), srcSize: (16, 16),
            logicalSize: Bounds(w: frame.w, h: 24), opaqueFullSurface: true)
        transaction.propertyUpdates = [sample, titlebarSample]
        if !resolved {
            var viewportResizing = LayerPropertyUpdate(nodeId: 2)
            viewportResizing.resizing = .autoresizing([.flexibleWidth, .flexibleHeight])
            var bufferResizing = LayerPropertyUpdate(nodeId: 3)
            bufferResizing.resizing = .scalesToFill
            var titlebarResizing = LayerPropertyUpdate(nodeId: 4)
            titlebarResizing.resizing = .autoresizing(.flexibleWidth)
            transaction.propertyUpdates += [viewportResizing, bufferResizing, titlebarResizing]
        }
        return transaction
    }

    @Test func gpuHeadless_aWindowWhoseRootAloneSpringsMatchesItsResolvedStillScene() throws {
        // The buffer is red on its left half and green on its right, so a
        // buffer drawn unscaled, offset, or cropped differs from one that
        // fills the viewport. The titlebar is blue.
        let buffers = [
            Self.surface: Self.buffer { $0 < 8 ? [230, 0, 0, 255] : [0, 230, 0, 255] },
            Self.titlebarSurface: Self.buffer { _ in [0, 0, 230, 255] },
        ]
        let motion = AnimationRecord(
            id: AnimationID(raw: 1), layerId: 1,
            animation: .springFrame(
                SpringFrameAnimation(
                    keyPath: .frame,
                    fromValue: Frame(left: 0, top: 20, right: 120, bottom: 180),
                    toValue: Frame(left: 140, top: 20, right: 380, bottom: 180),
                    mass: 1, stiffness: 676, damping: 52)),
            beginTimePending: true)
        let (animated, presented) = try Self.show(
            Self.window((x: 140, w: 240), resolved: false), of: buffers, moving: [motion])
        let frame = (x: presented.left, w: presented.right - presented.left)
        #expect(frame.x > 10 && frame.x < 130 && frame.w > 130 && frame.w < 230, "\(frame)")
        let still = try Self.show(
            Self.window(frame, resolved: true), of: buffers,
            moving: [Self.stay(at: frame.x)]
        ).pixels
        Self.expectSame(animated, still)

        // The buffer's halves meet at the viewport's middle, and the titlebar
        // spans the root's width.
        let middle = Int(frame.x + 4 + (frame.w - 8) / 2)
        let left = Self.pixel(animated, middle - 25, 100)
        let right = Self.pixel(animated, middle + 25, 100)
        #expect(left[0] > 200 && left[1] < 40, "red left of the middle: \(left)")
        #expect(right[1] > 200 && right[0] < 40, "green right of it: \(right)")
        #expect(Self.pixel(animated, Int(frame.x + frame.w) - 3, 30)[2] > 200)
    }
}
