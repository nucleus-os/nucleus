#if os(Linux)
import Glibc
import CompositorRenderRuntime
import CompositorServer
import NucleusConfig
import RenderServerTestSupport
import Renderer
import NucleusWindowClientContracts
import NucleusWindowClientWayland
import Testing
import WaylandClientDispatch

/// A client's buffers composite onto its output at the output's fractional
/// scale, through the renderer and offscreen presenter a session's
/// compositor uses, and read back pixel for pixel.
@MainActor
@Suite(.serialized)
struct ClientSurfaceCompositionTests {
    private static let outputID: UInt64 = 7
    /// The client's color, as BGRA bytes.
    private static let color: [UInt8] = [0x30, 0x90, 0xE0, 0xFF]

    /// An shm window at scale 1.5 attaches a buffer of its logical size times
    /// the scale and sets its logical size as the viewport destination. The
    /// output shows that buffer one buffer pixel per output pixel: the
    /// window's content rectangle is exactly the client's color, row by row.
    @Test func gpuDRM_anShmWindowCompositesAtFractionalScale() throws {
        let node = try requireRenderNode()
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 2880, pixelHeight: 1620)
                ],
                configuredOutputs: [OutputConfig(name: "DP-1", scale: 1.5)]))
        let client = try ShmClient(fixture: fixture)
        defer { client.close(fixture: fixture) }

        var configured: (width: Int32, height: Int32)?
        var scale: Double?
        client.window.onEvent = { event in
            switch event {
            case .configured(let width, let height, _): configured = (width, height)
            case .preferredScale(let value): scale = value
            case .closeRequested: break
            }
        }
        client.pump(fixture, until: { configured != nil })
        let logicalWidth: Int32 = 240
        let logicalHeight: Int32 = 120
        // The window maps at the scale it has before entering an output,
        // then renders again at the scale of the output it entered.
        try client.present(
            width: logicalWidth, height: logicalHeight, logicalWidth: logicalWidth,
            logicalHeight: logicalHeight, color: Self.color)
        var frame: UInt64 = 0
        while scale != 1.5, frame < 30 {
            client.pump(fixture)
            fixture.presentFrame()
            frame += 1
        }
        let preferred = try #require(scale)
        #expect(preferred == 1.5)
        // SHM has no pending acquire fence. Its next sampled commit must
        // still receive feedback from the offscreen presenter.
        let presentation = try #require(client.connection.presentation)
        let clock = NucleusSurfaceFrameClock(
            surface: client.window.surface,
            presentation: presentation,
            now: { 0 })
        clock.willPresent(aimingAt: nil)
        let pixelWidth = Int32((Double(logicalWidth) * preferred).rounded())
        let pixelHeight = Int32((Double(logicalHeight) * preferred).rounded())
        try client.present(
            width: pixelWidth, height: pixelHeight, logicalWidth: logicalWidth,
            logicalHeight: logicalHeight, color: Self.color)

        // Present until the window has opened and settled, a second of
        // frames at the output's refresh.
        for _ in 0..<60 {
            client.pump(fixture)
            fixture.presentFrame()
            frame += 1
        }
        client.pump(fixture)

        #expect(clock.grid.lastPresentation != nil)
        #expect(clock.grid.refreshNanoseconds > 0)
        let window = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == "shm-fractional" })
        // The window has settled, so it shows at its frame; its content is
        // the frame without the titlebar.
        let content = window.contentRect(forFrameRect: window.frame)
        let capture = try #require(fixture.capture(outputID: Self.outputID))
        #expect(capture.width == 2880 && capture.height == 1620)

        let left = Int((content.x * preferred).rounded())
        let top = Int((content.y * preferred).rounded())
        let middleRow = top + Int(pixelHeight) / 2
        let row = (0..<capture.width).filter {
            pixel(capture, x: $0, y: middleRow) == Self.color
        }
        // One output pixel per buffer pixel: the row through the middle of
        // the window holds exactly the buffer's width of the client's color,
        // starting where its content starts.
        #expect(row.count == Int(pixelWidth), "\(row.count) colored pixels in the middle row")
        #expect(row.first == left && row.last == left + Int(pixelWidth) - 1)
        let column = (0..<capture.height).filter {
            pixel(capture, x: left + Int(pixelWidth) / 2, y: $0) == Self.color
        }
        #expect(column.count == Int(pixelHeight))
        #expect(column.first == top)
    }

    /// Both buffers have a centered mark. If a resize uses buffer pixels as
    /// layer points, the mark drifts down and right until the spring settles.
    @Test func gpuDRM_fullscreenMotionKeepsFractionalContentCentered() throws {
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: try requireRenderNode(),
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 960, pixelHeight: 720)
                ],
                configuredOutputs: [OutputConfig(name: "DP-1", scale: 1.5)]))
        let client = try ShmClient(fixture: fixture)
        defer { client.close(fixture: fixture) }
        var configured: (Int32, Int32)?
        client.window.onEvent = { event in
            if case .configured(let w, let h, _) = event { configured = (w, h) }
        }
        func draw(_ width: Int32, _ height: Int32) throws {
            let w = width * 3 / 2, h = height * 3 / 2
            try client.present(width: w, height: h, logicalWidth: width, logicalHeight: height) {
                x, y in
                abs(x - Int(w / 2)) < w / 16 && abs(y - Int(h / 2)) < h / 16
                    ? Self.color : [0, 0, 0, 255]
            }
        }
        client.pump(fixture, until: { configured != nil })
        try draw(240, 120)
        client.pump(fixture)
        for _ in 0..<60 { fixture.presentFrame() }
        let window = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == "shm-fractional" })
        let initial = window.contentRect(forFrameRect: window.frame)
        configured = nil
        try client.window.setFullscreen(true)
        client.pump(fixture, until: { configured?.0 == 640 })
        let size = try #require(configured)
        try draw(size.0, size.1)
        client.pump(fixture)
        var moving = 0
        for _ in 0..<60 {
            guard fixture.presentFrame() else { break }
            let shown = try #require(
                fixture.desktop.sceneAuthor.presentedFrame(
                    surfaceID: UInt64(window.surfaceObjectId)))
            guard shown.width > Double(initial.width), shown.width < 639 else { continue }
            moving += 1
            let capture = try #require(fixture.capture(outputID: Self.outputID))
            let x = Int((shown.x + shown.width / 2) * 1.5)
            let y = Int((shown.y + shown.height / 2) * 1.5)
            #expect(pixel(capture, x: x, y: y) == Self.color)
        }
        #expect(moving > 0)
        #expect(window.frame.width == 640)
    }

    /// A window's new buffer on an idle output flips within two refreshes
    /// of its commit: the output composes it at the first deadline after the
    /// commit, and the frame is ready once the GPU measurably finishes it.
    @Test func gpuDRM_damageOnAnIdleOutputFlipsWithinTwoRefreshes() throws {
        let node = try requireRenderNode()
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 1920, pixelHeight: 1080)
                ]))
        let client = try ShmClient(fixture: fixture)
        defer { client.close(fixture: fixture) }
        var configured = false
        client.window.onEvent = { event in
            if case .configured = event { configured = true }
        }
        client.pump(fixture, until: { configured })
        try client.present(
            width: 240, height: 120, logicalWidth: 240, logicalHeight: 120, color: Self.color)
        // Let the window open and settle, then let the output go idle.
        for _ in 0..<60 {
            client.pump(fixture)
            fixture.presentFrame()
        }
        client.pump(fixture)
        let display = try #require(fixture.desktop.server.layout.display(id: Self.outputID))
        fixture.desktop.armFrames()
        #expect(display.clock.isIdle)
        // The window's first frames include first-use pipeline compiles,
        // which render-concurrency Phase 7 moves off the frame's path; the
        // damage frames below are what this pacing is about.
        let missedBefore = display.clock.missedFrames

        let refreshNs = display.clock.refreshNs
        for frame in 0..<10 {
            // Commit off the grid, a different fraction of a refresh each time.
            fixture.desktop.backend.advance(
                toNanoseconds: fixture.nowNs + refreshNs * UInt64(3 + frame) / 7)
            let presented = display.clock.presentedSerial
            try client.present(
                width: 240, height: 120, logicalWidth: 240, logicalHeight: 120,
                color: frame.isMultiple(of: 2) ? [0x10, 0x20, 0x30, 0xFF] : Self.color)
            client.pump(fixture)
            let committedNs = fixture.nowNs
            while display.clock.presentedSerial == presented,
                fixture.nowNs < committedNs + 10 * refreshNs
            {
                guard fixture.presentFrame() else {
                    Issue.record("frame \(frame): the commit armed no deadline")
                    break
                }
            }
            let flipNs = try #require(display.clock.lastFlipNs)
            #expect(
                flipNs - committedNs < 2 * refreshNs,
                "flipped \(flipNs - committedNs) ns after the commit; composition costs \(display.clock.compositionCostNs) ns"
            )
            client.pump(fixture)
        }
        #expect(display.clock.missedFrames == missedBefore)
    }

    /// A commit to a window nothing shows changes no pixel of the output, so
    /// the output is asked for a frame and presents none. The window's latest
    /// content is there when it returns.
    @Test func gpuDRM_commitsFromAMinimizedWindowPresentNothing() throws {
        let node = try requireRenderNode()
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 1920, pixelHeight: 1080)
                ]))
        let client = try ShmClient(fixture: fixture, title: "hidden")
        defer { client.close(fixture: fixture) }
        var configured = false
        client.window.onEvent = { event in
            if case .configured = event { configured = true }
        }
        client.pump(fixture, until: { configured })
        func settle() {
            for _ in 0..<60 {
                client.pump(fixture)
                fixture.presentFrame()
            }
        }
        func commit(_ color: [UInt8]) throws {
            try client.present(
                width: 240, height: 120, logicalWidth: 240, logicalHeight: 120, color: color)
            client.pump(fixture)
        }
        try commit(Self.color)
        settle()
        let window = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == "hidden" })
        let center = (x: Int(window.frame.x) + 120, y: Int(window.frame.y) + 60)
        let shown = try #require(fixture.capture(outputID: Self.outputID))
        #expect(pixel(shown, x: center.x, y: center.y) == Self.color)

        #expect(fixture.setMinimized(true, windowTitled: "hidden"))
        settle()
        let accepted = fixture.backend.submittedFrames
        let latest: [UInt8] = [0x10, 0x20, 0x30, 0xFF]
        for frame in 0..<6 {
            let asked = fixture.backend.replies[Self.outputID]?.request
            try commit(frame.isMultiple(of: 2) ? Self.color : latest)
            fixture.presentFrame()
            #expect(fixture.backend.replies[Self.outputID]?.request != asked)
        }
        #expect(fixture.backend.submittedFrames == accepted)

        #expect(fixture.setMinimized(false, windowTitled: "hidden"))
        settle()
        #expect(fixture.backend.submittedFrames > accepted)
        let returned = try #require(fixture.capture(outputID: Self.outputID))
        #expect(pixel(returned, x: center.x, y: center.y) == latest)
    }

    private func requireRenderNode() throws -> String {
        guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        return node
    }

    private func pixel(_ capture: RenderCorePixelCapture, x: Int, y: Int) -> [UInt8] {
        guard x >= 0, y >= 0, x < capture.width, y < capture.height else { return [] }
        let offset = (y * capture.width + x) * 4
        return Array(capture.pixels[offset..<(offset + 4)])
    }

}
#endif
