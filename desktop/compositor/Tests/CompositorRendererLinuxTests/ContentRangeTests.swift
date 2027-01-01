import BitmeadowGraphics
import RenderModel
import Testing

@testable import Renderer

/// A frame's content range follows what it draws: a scene of sRGB colors plans
/// standard, a Display P3 color beyond sRGB plans extended, and the scene
/// plans standard again once the color is gone.
@MainActor
@Suite struct ContentRangeTests {
    @Test func gpuHeadless_aFramesRangeFollowsTheColorsItDraws() throws {
        var scene = Transaction(contextId: compositorContextId)
        scene.created = [FrameDriverTests.layer(1, x: 0, y: 0, w: 64, h: 64)]
        scene.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try withNativeFrames(scene, side: 64) { frames in
            @MainActor func show(_ color: Color) throws -> (range: ContentRange, pixel: [UInt8]) {
                var update = LayerPropertyUpdate(nodeId: 1)
                update.backgroundColor = color
                var fill = Transaction(contextId: compositorContextId)
                fill.propertyUpdates = [update]
                try frames.edit(fill)
                frames.range = frames.drivers[0].contentRange(of: frames.draft())
                let center = (32 * 64 + 32) * 4
                return (frames.range, Array(try frames.show()[center..<center + 4]))
            }

            let orange = try show(Color(0.9, 0.5, 0.1, 1))
            #expect(orange.range == .standard)
            // Each of its channels lies halfway between two codes.
            let codes = [230, 128, 26, 255]
            #expect(
                zip(orange.pixel, codes).allSatisfy { abs(Int($0) - $1) <= 1 }, "\(orange.pixel)")

            // Display P3 red lies beyond sRGB: the frame plans extended, and
            // its target holds it, read back here clipped to sRGB red.
            let red = try show(Color(1, 0, 0, 1, in: .displayP3))
            #expect(red.range == .extended)
            #expect(red.pixel == [255, 0, 0, 255])

            let again = try show(Color(0.9, 0.5, 0.1, 1))
            #expect(again == orange)
        }
    }
}
