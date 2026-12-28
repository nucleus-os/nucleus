@testable import CompositionVulkan
@testable import FrameExecution
@testable import FramePlanning
import NucleusGraphics
import RenderModel
import Testing
import VulkanC

/// A picture shows the same whichever way its client stored it.
@MainActor
@Suite struct BufferTransformPixelTests {
    private static let surface = RepairPixelTests.client
    private static let picture = (width: 48, height: 32)
    private static let side = 80

    /// The picture's color at a pixel: every 8 × 8 block has its own.
    private static func color(_ x: Int, _ y: Int) -> [UInt8] {
        [UInt8(40 + x / 8 * 30), UInt8(40 + y / 8 * 50), 90, 255]
    }

    /// The picture as its client stores it, which `frames` samples.
    private static func stored(
        _ transform: BufferTransform, for frames: NativeFrames
    ) throws -> CompositionImage {
        let (width, height) = picture
        let size = transform.swapsAxes ? (height, width) : (width, height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let to = transform.apply(
                    x: Double(x) + 0.5, y: Double(y) + 0.5, width: Double(width),
                    height: Double(height))
                let offset = (Int(to.y) * size.0 + Int(to.x)) * 4
                pixels.replaceSubrange(offset..<offset + 4, with: color(x, y))
            }
        }
        return try frames.composer.makeImage(
            width: Int32(size.0), height: Int32(size.1), format: VK_FORMAT_R8G8B8A8_UNORM,
            pixels: pixels)
    }

    /// The picture inside a parent that cuts its left and lower edges.
    private static func scene() -> Transaction {
        var parent = FrameDriverTests.layer(1, x: 13, y: 7, w: 60, h: 21)
        parent.clip = RenderClip(
            rect: (0, 0, 60, 21), radii: (0, 0, 0, 0), antiAlias: false, transform: .identity)
        var content = FrameDriverTests.layer(2, x: -3, y: 0, w: 48, h: 32)
        content.initialContent = .external(ClientSurfaceID(raw: surface))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [parent, content]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        return transaction
    }

    /// Have it show `crop` of the picture, `zoom` times its size.
    private static func edit(
        _ transform: BufferTransform, crop: BufferPixelRect, zoom: Float
    ) -> Transaction {
        let source = transform.apply(
            to: crop, width: Double(picture.width), height: Double(picture.height))
        let size = Bounds(w: Float(crop.width) * zoom, h: Float(crop.height) * zoom)
        var update = LayerPropertyUpdate(nodeId: 2)
        update.bounds = size
        update.contentSample = ContentSample(
            sourceSurfaceId: UInt64(surface), srcOrigin: (Float(source.x), Float(source.y)),
            srcSize: (Float(source.width), Float(source.height)), transform: transform,
            logicalSize: size, opaqueFullSurface: true)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        return transaction
    }

    /// A client that fills its rounded window hides what lies beneath its
    /// middle, which is not drawn, and shows it at the corners. Both layers
    /// beneath it show there, one of them translucent.
    @Test func gpuHeadless_opaqueInteriorPreservesThePictureAtRoundedEdges() throws {
        var ground = FrameDriverTests.layer(1, x: 0, y: 0, w: 80, h: 80)
        ground.visualStyle = VisualStyle(backgroundColor: Color(0.8, 0.2, 0.1, 1))
        var veil = FrameDriverTests.layer(2, x: 0, y: 0, w: 80, h: 80)
        veil.initialContent = .external(ClientSurfaceID(raw: Self.surface))
        var window = FrameDriverTests.layer(3, x: 16, y: 14, w: 48, h: 32)
        window.initialContent = .external(ClientSurfaceID(raw: Self.surface))
        var scene = Transaction(contextId: compositorContextId)
        scene.created = [ground, veil, window]
        scene.inserted = (1...3).map { LayerInserted(nodeId: $0, parentId: 0, index: .max) }
        scene.propertyUpdates = scene.created.dropFirst().map { layer in
            var update = LayerPropertyUpdate(nodeId: layer.nodeId)
            update.contentSample = ContentSample(
                sourceSurfaceId: UInt64(Self.surface), srcSize: (48, 32),
                logicalSize: layer.bounds, opaqueFullSurface: true)
            if layer.nodeId == 2 { update.opacity = 0.5 }
            if layer.nodeId == 3 { update.cornerRadii = (8, 5, 6, 9) }
            return update
        }
        try withNativeFrames(scene, side: UInt32(Self.side)) { frames in
            frames.isDirect = true
            frames.commit(try Self.stored(.none, for: frames))
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            let rendered = try frames.render(frames.prepare(), into: image, history: history)
            frames.answer()
            let composition = rendered.scene.composition
            guard case .draw(let pieces) = composition.passes.first else {
                Issue.record("the opaque ground did not begin the frame")
                return
            }
            #expect(pieces.map(\.operation) == [0, 1, 1, 1, 1, 2])
            #expect(composition.coverage.clear == 0)
            #expect(Region(pieces[0].area) == composition.area)
            #expect(try frames.compare(image, frames.redraw(), "whole"))

            var move = LayerPropertyUpdate(nodeId: 3)
            move.position = Point2D(x: 18, y: 15)
            var change = Transaction(contextId: compositorContextId)
            change.propertyUpdates = [move]
            try frames.edit(change)
            let repaired = try frames.render(frames.prepare(), into: image, history: history)
            #expect(repaired.written != nil)
            #expect(try frames.compare(image, frames.redraw(), "repaired"))
        }
    }

    @Test func gpuHeadless_aTurnedBufferShowsTheUprightPicture() throws {
        try withNativeFrames(Self.scene(), side: UInt32(Self.side)) { frames in
            @MainActor func show(
                _ transform: BufferTransform, crop: BufferPixelRect, zoom: Float
            ) throws -> [UInt8] {
                frames.commit(try Self.stored(transform, for: frames))
                try frames.edit(Self.edit(transform, crop: crop, zoom: zoom))
                return try frames.show()
            }
            let whole = BufferPixelRect(
                width: Double(Self.picture.width), height: Double(Self.picture.height))
            let crop = BufferPixelRect(x: 8, y: 8, width: 24, height: 16)
            for (crop, zoom) in [(whole, Float(1)), (crop, 1), (crop, 2)] {
                let upright = try show(.none, crop: crop, zoom: zoom)
                // The picture itself, from the first column its parent shows.
                let at = (9 * Self.side + 14) * 4
                let from = (
                    Int(crop.x + 4.5 / Double(zoom)), Int(crop.y + 2.5 / Double(zoom))
                )
                #expect(
                    zip(upright[at..<at + 4], Self.color(from.0, from.1))
                        .allSatisfy { abs(Int($0) - Int($1)) <= 1 })
                for raw in UInt8(1)...7 {
                    let transform = try #require(BufferTransform(rawValue: raw))
                    let turned = try show(transform, crop: crop, zoom: zoom)
                    let differing = zip(turned, upright).filter { abs(Int($0) - Int($1)) > 1 }
                    #expect(
                        differing.isEmpty,
                        "\(transform) at \(zoom)x: \(differing.count) channels differ")
                }
            }
        }
    }
}
