import Dispatch
import Foundation
import CompositorServer
import CompositorServerTypes
import BitmeadowRendering
import Testing

@testable import CompositorPolicy

@Suite
@MainActor
struct ServerCursorThemeServiceTests {
    @Test func aMissAppliesFallbackWithoutWaitingForFilesystemWork() async {
        let gate = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let server = BitmeadowCompositorServer()
        let service = ServerCursorThemeService(
            server: server,
            fallback: cursorImage(byte: 1)
        ) { _ in
            started.signal()
            gate.wait()
            return cursorImage(byte: 2)
        }

        service.applyNamed("busy")
        #expect(server.cursor.shapeName == "busy")
        #expect(server.cursor.pixels.first == 1)
        await Task.detached { started.wait() }.value
        #expect(server.cursor.pixels.first == 1)
        gate.signal()
        await waitForCursorByte(2, on: server)
        #expect(server.cursor.pixels.first == 2)
    }

    @Test func aStaleCompletionCannotReplaceTheNewestCursor() async {
        let slowGate = DispatchSemaphore(value: 0)
        let slowStarted = DispatchSemaphore(value: 0)
        let server = BitmeadowCompositorServer()
        let service = ServerCursorThemeService(
            server: server,
            fallback: cursorImage(byte: 1)
        ) { key in
            if key.name == "slow" {
                slowStarted.signal()
                slowGate.wait()
                return cursorImage(byte: 2)
            }
            return cursorImage(byte: 3)
        }
        service.applyNamed("slow")
        await Task.detached { slowStarted.wait() }.value
        service.applyNamed("fast")
        await waitForCursorByte(3, on: server)
        #expect(server.cursor.shapeName == "fast")
        #expect(server.cursor.pixels.first == 3)
        slowGate.signal()
        try? await Task.sleep(for: .milliseconds(10))
        #expect(server.cursor.shapeName == "fast")
        #expect(server.cursor.pixels.first == 3)
    }

    /// A new theme redraws the shape that shows and every one after it, and
    /// leaves a client's own cursor alone.
    @Test func aThemeKeepsTheShape() async {
        let server = BitmeadowCompositorServer()
        let service = ServerCursorThemeService(
            server: server, fallback: cursorImage(byte: 1)
        ) { key in
            cursorImage(byte: (key.theme == "other" ? 10 : 20) + (key.name == "text" ? 1 : 0))
        }
        service.applyNamed("text")
        await waitForCursorByte(21, on: server)
        service.setTheme("other")
        await waitForCursorByte(11, on: server)
        #expect(server.cursor.pixels.first == 11)
        #expect(server.cursor.shapeName == "text")

        server.cursor.setImage(
            CursorImage(
                pixels: [9, 9, 9, 9], width: 1, height: 1, hotPixelX: 0, hotPixelY: 0, scale: 1))
        service.setTheme("default")
        try? await Task.sleep(for: .milliseconds(10))
        #expect(server.cursor.pixels.first == 9)
        service.applyNamed("text")
        await waitForCursorByte(21, on: server)
        #expect(server.cursor.pixels.first == 21)
    }

    /// Each display's scale has its own picture, read when the display comes.
    @Test func theThemeIsReadAtEachDisplaysScale() async throws {
        let server = BitmeadowCompositorServer()
        let service = ServerCursorThemeService(
            server: server, fallback: cursorImage(byte: 1)
        ) { key in
            let size = key.size
            return XCursorImage(
                width: size, height: size, hotSpotX: size / 4, hotSpotY: 0, nominalSize: size,
                pixels: Data(repeating: UInt8(size), count: Int(size * size) * 4))
        }
        var mode = WireDisplayMode()
        mode.pixelWidth = 1920
        mode.pixelHeight = 1080
        mode.refreshMhz = 60_000
        service.applyNamed("default")
        await waitForCursorByte(24, on: server)
        for (id, scale) in [(UInt64(1), 1.75), (2, 3)] {
            server.applyDisplay(
                OutputState(id: id, name: "\(id)", mode: mode, fractionalScale: scale),
                primary: id == 1)
            service.displaysChanged()
            let size = Int32(24 * scale)
            server.events.setCursor(x: 100, y: 100)
            let deadline = ContinuousClock.now + .seconds(2)
            while server.outputCursor(on: id)?.pixels.first != UInt8(size),
                ContinuousClock.now < deadline
            {
                try await Task.sleep(for: .milliseconds(1))
            }
            let shown = try #require(server.outputCursor(on: id))
            #expect(shown.width == size && shown.x == Int32(100 * scale) - size / 4)
        }
    }
}

@MainActor
private func waitForCursorByte(
    _ byte: UInt8,
    on server: BitmeadowCompositorServer
) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while server.cursor.pixels.first != byte, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(1))
    }
}

private func cursorImage(byte: UInt8) -> XCursorImage {
    XCursorImage(
        width: 1,
        height: 1,
        hotSpotX: 0,
        hotSpotY: 0,
        nominalSize: 24,
        pixels: Data([byte, byte, byte, byte]))
}
