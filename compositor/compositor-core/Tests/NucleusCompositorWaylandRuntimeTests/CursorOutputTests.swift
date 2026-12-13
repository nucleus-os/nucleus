import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusCompositorWindowScene
import NucleusLayers
import NucleusRenderer
import Testing

@testable import NucleusCompositorWaylandRuntime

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
            pixels: Array(repeating: 255, count: 16 * 8 * 4),
            width: 16, height: 8, hotSpotX: 4, hotSpotY: 2)
        server.events.setCursor(x: 639, y: 20)
        let left = try #require(server.outputCursor(on: 1))
        let right = try #require(server.outputCursor(on: 2))
        #expect(left.x == 635 && left.y == 18)
        #expect(right.x == -6 && right.y == 28)
        #expect(left.generation == right.generation)
        #expect(right.overlay.x == right.x && right.overlay.y == right.y)
        server.events.setCursor(x: 650, y: 20)
        #expect(server.outputCursor(on: 1) == nil)
        #expect(server.outputCursor(on: 2)?.x == 11)
        server.cursor.hide()
        #expect(server.outputCursor(on: 2) == nil)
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
        cursor.setImage(pixels: [1, 2, 3, 255], width: 1, height: 1, hotSpotX: 0, hotSpotY: 0)
        #expect(driver.sessionLockBegin())
        #expect(binding.surfaceId == 0)
        #expect(cursor.pixels.isEmpty)
        binding.bind(surfaceId: 22, hotspotX: 0, hotspotY: 0)
        cursor.setImage(pixels: [4, 5, 6, 255], width: 1, height: 1, hotSpotX: 0, hotSpotY: 0)
        driver.sessionLockEnd()
        #expect(binding.surfaceId == 0)
        #expect(cursor.pixels.isEmpty)
    }
}
