import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Layers
import Renderer
import Testing

@testable import CompositorWaylandRuntime

@MainActor
@Suite struct CursorOutputTests {
    @Test func theHotSpotProjectsOnceAcrossMixedScaleOutputs() throws {
        let graph = WaylandTestGraph()
        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        let server = graph.server
        server.applyDisplay(OutputState(id: 1, name: "A", mode: mode), primary: true)
        server.applyDisplay(
            OutputState(
                id: 2, name: "B", mode: mode, logicalX: 640,
                fractionalScale: 1.5), primary: false)
        server.cursor.setImage(
            CursorImage(
                pixels: Array(repeating: 255, count: 16 * 8 * 4), width: 16, height: 8,
                hotPixelX: 4,
                hotPixelY: 2, scale: 1))
        server.events.setCursor(x: 639, y: 20)
        let left = try #require(server.outputCursor(on: 1))
        let right = try #require(server.outputCursor(on: 2))
        #expect(left.x == 635 && left.y == 18)
        // 24 by 12 there, its hot spot at 6, 3.
        #expect(right.x == -8 && right.y == 27)
        #expect(right.width == 24 && right.height == 12)
        #expect(left.generation != right.generation)
        server.events.setCursor(x: 650, y: 20)
        #expect(server.outputCursor(on: 1) == nil)
        #expect(server.outputCursor(on: 2)?.x == 9)
        server.cursor.hide()
        #expect(server.outputCursor(on: 2) == nil)
    }

    /// The marked pixel of a cursor is drawn on the pixel the pointer is in,
    /// the one a press reaches, and the cursor keeps its size in points.
    @Test(arguments: [1, 1.25, 1.5, 1.75, 2, 2.5, 3], [1.0, 2, 3])
    func theHotSpotIsDrawnWhereAPressLands(scale: Double, density: Double) throws {
        let server = WaylandTestGraph().server
        var mode = WireDisplayMode()
        mode.pixelWidth = 3840
        mode.pixelHeight = 2160
        mode.refreshMhz = 60_000
        server.applyDisplay(
            OutputState(id: 1, name: "A", mode: mode, fractionalScale: scale), primary: true)
        // 24 points wide, marked over one point at 7, 5.
        let side = Int(24 * density)
        let mark = (x: Int(7 * density), y: Int(5 * density))
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in mark.y..<mark.y + Int(density) {
            for x in mark.x..<mark.x + Int(density) {
                for channel in 0..<4 { pixels[(y * side + x) * 4 + channel] = 255 }
            }
        }
        server.cursor.setImage(
            CursorImage(
                pixels: pixels, width: UInt32(side), height: UInt32(side), pointWidth: 24,
                pointHeight: 24, hotSpotX: 7, hotSpotY: 5))
        // Every pixel in a row, as a pointer that moves by whole pixels
        // crosses them, and places between them.
        for step in 0..<200 {
            let place = 300 + Double(step) * 0.5
            server.events.setCursor(x: place / scale, y: (place + 40) / scale)
            let shown = try #require(server.outputCursor(on: 1))
            #expect(abs(Double(shown.width) - 24 * scale) <= 24 * scale / 7 + 0.5)
            let hot = (x: Int(place) - Int(shown.x), y: Int(place) + 40 - Int(shown.y))
            let alpha = shown.pixels[(hot.y * Int(shown.width) + hot.x) * 4 + 3]
            #expect(alpha > 96, "at \(place): \(hot) of \(shown.width) is not the mark")
        }
    }

    @Test func neitherSideOfTheLockInheritsAClientCursor() throws {
        let graph = WaylandTestGraph()
        let sink = InMemoryCommitSink()
        let runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        let driver = runtime.sessionLockDriver
        let cursor = graph.server.cursor
        let binding = graph.model.pointerCursorSurface
        binding.bind(surfaceId: 11, hotspotX: 0, hotspotY: 0)
        cursor.setImage(
            CursorImage(
                pixels: [1, 2, 3, 255], width: 1, height: 1, hotPixelX: 0,
                hotPixelY: 0, scale: 1))
        #expect(driver.sessionLockBegin())
        #expect(binding.surfaceId == 0)
        #expect(cursor.pixels.isEmpty)
        binding.bind(surfaceId: 22, hotspotX: 0, hotspotY: 0)
        cursor.setImage(
            CursorImage(
                pixels: [4, 5, 6, 255], width: 1, height: 1, hotPixelX: 0,
                hotPixelY: 0, scale: 1))
        driver.sessionLockEnd()
        #expect(binding.surfaceId == 0)
        #expect(cursor.pixels.isEmpty)
    }
}
