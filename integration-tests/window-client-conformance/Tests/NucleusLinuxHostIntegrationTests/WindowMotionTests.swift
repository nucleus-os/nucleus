#if os(Linux)
import Glibc
import NucleusCompositorRenderRuntime
import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusCompositorWindowScene
import NucleusRenderServerTestSupport
import NucleusRenderer
import Testing

/// Window layout changes as a session shows them: a tile is a layout
/// transaction that lands at an output's latch, and the window eases to its
/// new frame in the renderer's store. A move needs nothing from the client; a
/// resize waits for the client's buffer at the new size, or for its timeout.
@MainActor
@Suite(.serialized)
struct WindowMotionTests {
    private static let outputID: UInt64 = 7
    private static let color: [UInt8] = [0x30, 0x90, 0xE0, 0xFF]
    private static let tileAction: UInt8 = 6

    private enum Tile: UInt32 {
        case left = 1, right = 2, topLeft = 5, topRight = 6
    }

    /// A fixture with one 1920×1080 output and one shm window that opened,
    /// presented 400×300, and settled.
    private struct Scene {
        let fixture: WaylandRouterTestFixture
        let client: ShmClient
        let window: Window
        let surfaceID: UInt64
        /// The content size of the latest configure.
        var configured: () -> (width: Int32, height: Int32)?
    }

    private func scene() throws -> Scene {
        let node = try requireRenderNode()
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 1920, pixelHeight: 1080)
                ]))
        let client = try ShmClient(fixture: fixture, title: "motion")
        let latest = Latest()
        client.window.onEvent = { event in
            if case .configured(let width, let height, _) = event {
                latest.size = (width, height)
            }
        }
        client.pump(fixture, until: { latest.size != nil })
        try client.present(
            width: 400, height: 300, logicalWidth: 400, logicalHeight: 300, color: Self.color)
        let window = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == "motion" })
        let scene = Scene(
            fixture: fixture, client: client, window: window,
            surfaceID: UInt64(window.surfaceObjectId), configured: { latest.size })
        settle(scene)
        #expect(window.frame.width >= 400 && window.frame.height >= 300)
        return scene
    }

    @MainActor private final class Latest {
        var size: (width: Int32, height: Int32)?
    }

    /// Run a second of frames, serving the client between them.
    private func settle(_ scene: Scene) {
        let end = scene.fixture.nowNs + 1_000_000_000
        while scene.fixture.nowNs < end {
            scene.client.pump(scene.fixture)
            if !scene.fixture.presentFrame() {
                scene.fixture.run(untilNanoseconds: min(end, scene.fixture.nowNs + 16_000_000))
            }
        }
        scene.client.pump(scene.fixture)
    }

    private func tile(_ scene: Scene, _ tile: Tile) {
        scene.fixture.desktop.wayland.executeDeferredAction(
            kind: Self.tileAction, value: tile.rawValue)
        scene.client.pump(scene.fixture)
    }

    /// The color a client's answer to a resize draws, distinct from its first
    /// content so a capture tells the two apart.
    private static let answerColor: [UInt8] = [0xE0, 0x30, 0x50, 0xFF]

    /// Present a buffer at the size of the latest configure.
    private func answer(_ scene: Scene, color: [UInt8] = Self.color) throws {
        let size = try #require(scene.configured())
        try scene.client.present(
            width: size.width, height: size.height, logicalWidth: size.width,
            logicalHeight: size.height, color: color)
        scene.client.pump(scene.fixture)
    }

    private var author: (Scene) -> WindowSceneAuthor { { $0.fixture.desktop.sceneAuthor } }

    private func liveSnapshots(_ scene: Scene) -> Int {
        scene.fixture.desktop.server.renderService?.liveSnapshotCount ?? -1
    }

    /// A tile that keeps the window's size moves it at the next frame, with
    /// no round trip to the client, easing from where it showed.
    @Test func gpuDRM_aMoveAtTheSameSizeEasesAtOnceWithoutTheClient() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        tile(scene, .topLeft)
        try answer(scene)
        settle(scene)
        let left = scene.window.frame
        #expect(left.x == 0 && left.y == 0)
        #expect(!author(scene).isAnimating(surfaceID: scene.surfaceID))

        tile(scene, .topRight)
        #expect(scene.fixture.presentFrame())
        #expect(scene.window.frame.x == 960)
        #expect(scene.window.frame.width == left.width && scene.window.frame.height == left.height)
        #expect(author(scene).isAnimating(surfaceID: scene.surfaceID))
        #expect(liveSnapshots(scene) == 0, "a move takes no snapshot")
        #expect(scene.fixture.presentFrame())
        let shown = try #require(author(scene).presentedFrame(surfaceID: scene.surfaceID))
        #expect(shown.x > 0 && shown.x < 960, "shows at x \(shown.x) mid-motion")

        // The motion presents a frame at every refresh until it rests, with
        // nothing from the client. The virtual output flips each frame after
        // its measured composition, so a composition that compiles a pipeline
        // on first use can land one refresh late; render-concurrency Phase 7
        // takes those compiles off the frame's path.
        var frames = 0
        var lateFrames = 0
        while author(scene).isAnimating(surfaceID: scene.surfaceID), frames < 120 {
            let before = scene.fixture.nowNs
            #expect(scene.fixture.presentFrame(), "frame \(frames) of the motion did not submit")
            if scene.fixture.nowNs - before > 17_000_000 { lateFrames += 1 }
            frames += 1
        }
        #expect(frames > 5 && frames < 120)
        #expect(lateFrames <= 1, "\(lateFrames) of \(frames) motion frames skipped a refresh")
        #expect(author(scene).presentedFrame(surfaceID: scene.surfaceID)?.x == 960)
    }

    /// A tile that resizes the window waits for the client's buffer at the
    /// new size; when it lands, the window eases to its new frame while a
    /// snapshot of its old content dissolves into the new.
    @Test func gpuDRM_aResizeLandsWhenTheClientAnswers() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        let before = scene.window.frame
        tile(scene, .left)
        scene.fixture.run(untilNanoseconds: scene.fixture.nowNs + 100_000_000)
        #expect(scene.window.frame == before, "the frame waits for the client")
        #expect(liveSnapshots(scene) == 1)

        try answer(scene)
        #expect(scene.fixture.presentFrame())
        #expect(scene.window.frame.x == 0 && scene.window.frame.height == 1080)
        #expect(author(scene).isAnimating(surfaceID: scene.surfaceID))

        settle(scene)
        #expect(!author(scene).isAnimating(surfaceID: scene.surfaceID))
        #expect(liveSnapshots(scene) == 0)
    }

    /// A client that does not answer a resize within its timeout gets its
    /// new frame anyway, its old content scaled into it; its buffer, when it
    /// comes, dissolves in.
    @Test func gpuDRM_aResizeLandsAtItsTimeoutWithoutTheClient() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        tile(scene, .right)
        scene.fixture.run(untilNanoseconds: scene.fixture.nowNs + 200_000_000)
        #expect(scene.window.frame.x == 960 && scene.window.frame.height == 1080)
        #expect(liveSnapshots(scene) == 1)

        try answer(scene)
        settle(scene)
        #expect(!author(scene).isAnimating(surfaceID: scene.surfaceID))
        #expect(liveSnapshots(scene) == 0)
    }

    /// A content rect the window showed at a refresh: where its frame puts
    /// it, where the capture shows content, and stray content pixels outside.
    private struct Box {
        var x, y, width, height: Double
    }

    private struct Shown: CustomStringConvertible {
        var x, y, width, height: Double
        var at: UInt64 = 0
        var content: Box?
        var stray = 0

        init(x: Double, y: Double, width: Double, height: Double) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }

        var description: String {
            let rect = "\(Int(x)),\(Int(y)) \(Int(width))x\(Int(height))"
            let shows = content.map {
                "\(Int($0.x)),\(Int($0.y)) \(Int($0.width))x\(Int($0.height))"
            }
            return "\(at / 1_000_000)ms frame \(rect) content \(shows ?? "none") stray \(stray)"
        }

        /// Whether the capture's content fills the content rect, within the
        /// rounded, filtered edge.
        var contentFillsRect: Bool {
            guard let content else { return false }
            return abs(content.x - x) <= 3 && abs(content.y - y) <= 3
                && abs(content.width - width) <= 4 && abs(content.height - height) <= 4
                && stray == 0
        }
    }

    /// The frame the window shows at each refresh from a resizing tile until
    /// it rests, with the client answering the tile's configure `answerAfterNs`
    /// after it in `answerColor`, as a terminal that debounces its resizes
    /// does. Each refresh also records where the capture shows the window's
    /// content and how many content pixels fall outside its content rect.
    private func presentedPath(
        _ scene: Scene, _ tile: Tile, answerAfterNs: UInt64
    ) throws -> [Shown] {
        let start = scene.fixture.nowNs
        self.tile(scene, tile)
        var path: [Shown] = []
        var answered = false
        while path.count < 240 {
            if !answered, scene.fixture.nowNs >= start + answerAfterNs {
                try answer(scene, color: Self.answerColor)
                answered = true
            }
            scene.client.pump(scene.fixture)
            if !scene.fixture.presentFrame() {
                scene.fixture.run(untilNanoseconds: scene.fixture.nowNs + 8_000_000)
                continue
            }
            let shown = try #require(author(scene).presentedFrame(surfaceID: scene.surfaceID))
            let insets = scene.window.chromeInsets
            var frame = Shown(
                x: shown.x + insets.left, y: shown.y + insets.top,
                width: shown.width - insets.horizontal, height: shown.height - insets.vertical)
            let capture = try #require(scene.fixture.capture(outputID: Self.outputID))
            (frame.content, frame.stray) = contentPixels(capture, within: frame)
            frame.at = scene.fixture.nowNs - start
            path.append(frame)
            if answered, !author(scene).isAnimating(surfaceID: scene.surfaceID) { break }
        }
        return path
    }

    /// Whether `pixel` is the window's first color, its answer's, or a blend
    /// of the two, as a dissolve shows them.
    private static func isContent(_ pixel: ArraySlice<UInt8>) -> Bool {
        let from = color.prefix(3).map(Double.init)
        let to = answerColor.prefix(3).map(Double.init)
        let value = pixel.prefix(3).map(Double.init)
        let t = (value[0] - from[0]) / (to[0] - from[0])
        guard t >= -0.05, t <= 1.05 else { return false }
        return (0..<3).allSatisfy { abs(value[$0] - (from[$0] + t * (to[$0] - from[$0]))) <= 8 }
    }

    /// The bounds of the window's content pixels in `capture`, and how many
    /// lie outside `rect` grown by two pixels for the rounded, filtered edge.
    private func contentPixels(
        _ capture: RenderCorePixelCapture, within rect: Shown
    ) -> (Box?, Int) {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, stray = 0
        for y in 0..<capture.height {
            for x in 0..<capture.width {
                let offset = (y * capture.width + x) * 4
                guard Self.isContent(capture.pixels[offset..<(offset + 4)]) else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
                let fx = Double(x), fy = Double(y)
                if fx < rect.x - 2 || fy < rect.y - 2 || fx > rect.x + rect.width + 2
                    || fy > rect.y + rect.height + 2
                {
                    stray += 1
                }
            }
        }
        guard maxX >= 0 else { return (nil, stray) }
        return (
            Box(
                x: Double(minX), y: Double(minY), width: Double(maxX - minX + 1),
                height: Double(maxY - minY + 1)), stray
        )
    }

    /// Whether the path eases from `from` to `to` without a jump: every
    /// refresh moves the frame by less than a third of the way.
    private func easesSmoothly(_ path: [Shown], from: WindowRect, to: WindowRect) -> Bool {
        let span = max(
            abs(Double(to.x) - from.x), abs(to.y - from.y),
            abs(Double(to.width) - Double(from.width)),
            abs(Double(to.height) - Double(from.height)), 1)
        return zip(path, path.dropFirst()).allSatisfy { a, b in
            max(abs(b.x - a.x), abs(b.y - a.y), abs(b.width - a.width), abs(b.height - a.height))
                < span / 3
        }
    }

    /// A resizing tile whose client answers after the timeout, mid-motion,
    /// eases all the way: its buffer arriving changes what the window shows,
    /// not where it is.
    @Test func gpuDRM_aLateAnswerMidMotionKeepsTheMotionEasing() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        let before = scene.window.frame
        let path = try presentedPath(scene, .left, answerAfterNs: 250_000_000)
        let after = scene.window.frame
        #expect(after.x == 0 && after.height == 1080)
        let described = path.map(\.description).joined(separator: "\n")
        #expect(easesSmoothly(path, from: before, to: after), "the window jumped:\n\(described)")
        let filled = path.allSatisfy(\.contentFillsRect)
        #expect(filled, "content left the window's content rect:\n\(described)")
    }

    /// A resizing tile whose client answers in time eases all the way.
    @Test func gpuDRM_aPromptAnswerEasesAllTheWay() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        let before = scene.window.frame
        let path = try presentedPath(scene, .left, answerAfterNs: 30_000_000)
        let after = scene.window.frame
        let described = path.map(\.description).joined(separator: "\n")
        #expect(easesSmoothly(path, from: before, to: after), "the window jumped:\n\(described)")
        let filled = path.allSatisfy(\.contentFillsRect)
        #expect(filled, "content left the window's content rect:\n\(described)")
    }

    /// Pressing a window's titlebar while it moves stops the motion where the
    /// window shows; the drag then moves its frame with the pointer at once.
    @Test func gpuDRM_aDragStopsTheMotionWhereTheWindowShows() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        tile(scene, .topLeft)
        try answer(scene)
        settle(scene)
        tile(scene, .topRight)
        for _ in 0..<4 { #expect(scene.fixture.presentFrame()) }
        let shown = try #require(author(scene).presentedFrame(surfaceID: scene.surfaceID))
        #expect(shown.x > 0 && shown.x < 960)

        // The press lands mid-titlebar on the model's frame, where input goes.
        let frame = scene.window.frame
        let titlebarY = frame.y + scene.window.chromeInsets.top / 2
        #expect(scene.window.chromeInsets.top > 12)
        movePointer(scene, toX: frame.x + Double(frame.width) / 2, y: titlebarY)
        button(scene, down: true)
        #expect(!author(scene).isAnimating(surfaceID: scene.surfaceID))
        #expect(abs(scene.window.frame.x - shown.x) <= 1, "\(scene.window.frame.x) vs \(shown.x)")
        // Dragging a tiled window restores its floating size under the
        // pointer; from there the frame follows the pointer exactly, at once.
        movePointer(scene, toX: frame.x + Double(frame.width) / 2 + 50, y: titlebarY + 30)
        let start = scene.window.frame
        movePointer(scene, toX: frame.x + Double(frame.width) / 2 + 80, y: titlebarY + 70)
        #expect(
            scene.window.frame.x == start.x + 30 && scene.window.frame.y == start.y + 40,
            "from \(start) to \(scene.window.frame)")
        #expect(scene.fixture.presentFrame())
        #expect(!author(scene).isAnimating(surfaceID: scene.surfaceID))
        button(scene, down: false)
    }

    /// An interactive resize changes the frame only when the client's buffer
    /// at the new size latches, so it never shows content stretched off its
    /// size.
    @Test func gpuDRM_anInteractiveResizeNeverShowsStretchedContent() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        let frame = scene.window.frame
        let edgeX = frame.x + Double(frame.width) + 2
        let midY = frame.y + Double(frame.height) / 2
        movePointer(scene, toX: edgeX, y: midY)
        button(scene, down: true)
        var grew = false
        for step in 1...12 {
            movePointer(scene, toX: edgeX + Double(step * 10), y: midY)
            // The client answers every other step.
            if step.isMultiple(of: 2) {
                try answer(scene)
            } else {
                scene.client.pump(scene.fixture)
            }
            scene.fixture.presentFrame()
            let committed = scene.window.committedFrameSize()
            #expect(
                Double(scene.window.frame.width) == committed.w.rounded(.up),
                "step \(step): frame \(scene.window.frame.width) over content \(committed.w)")
            grew = grew || scene.window.frame.width > frame.width
        }
        button(scene, down: false)
        #expect(grew)
    }

    /// Move the pointer to `x`, `y` through the input path.
    private func movePointer(_ scene: Scene, toX x: Double, y: Double) {
        let events = scene.fixture.desktop.server.events
        var record = WireEventRecord(
            kind: .mouseMoved, timestampNs: scene.fixture.nowNs, x: x, y: y)
        record.data0 = (x - events.cursorX).bitPattern
        record.data1 = (y - events.cursorY).bitPattern
        record.data2 = record.data0
        record.data3 = record.data1
        scene.fixture.desktop.wayland.dispatchInputEvent(record, pointerFrame: true)
    }

    private func button(_ scene: Scene, down: Bool) {
        let events = scene.fixture.desktop.server.events
        let record = WireEventRecord(
            kind: down ? .leftMouseDown : .leftMouseUp, timestampNs: scene.fixture.nowNs,
            x: events.cursorX, y: events.cursorY, data0: 0x110)
        scene.fixture.desktop.wayland.dispatchInputEvent(record, pointerFrame: true)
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
}
#endif
