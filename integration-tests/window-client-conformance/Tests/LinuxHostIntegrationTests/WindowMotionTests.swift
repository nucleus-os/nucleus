#if os(Linux)
import Glibc
import CompositorRenderRuntime
import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import RenderServerTestSupport
import Renderer
import Testing
import WaylandClientDispatch
import WaylandProtocolTypes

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
    private struct Scene: CustomReflectable {
        /// A failed expectation prints the scene's name, not its windows.
        nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }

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

    /// Run a second of frames and on until the window rests, serving the client
    /// between them. The first frame alone can take the second: the renderer
    /// compiles its pipelines before it, and the clock runs on.
    private func settle(_ scene: Scene) {
        let end = scene.fixture.nowNs + 1_000_000_000
        let deadline = ContinuousClock.now + .seconds(10)
        while scene.fixture.nowNs < end
            || author(scene).isAnimating(surfaceID: scene.surfaceID)
                && ContinuousClock.now < deadline
        {
            scene.client.pump(scene.fixture)
            if !scene.fixture.presentFrame() {
                scene.fixture.run(untilNanoseconds: scene.fixture.nowNs + 16_000_000)
            }
        }
        scene.client.pump(scene.fixture)
    }

    /// Present the motion's frames until the window shows away from `x`,
    /// where it starts. Its first step draws what the output already shows,
    /// so the frame before the first submitted one may submit nothing.
    private func startMoving(_ scene: Scene, from x: Double) throws -> Double {
        var shown = x
        for _ in 0..<3 where shown == x {
            scene.fixture.presentFrame()
            shown = try #require(author(scene).presentedFrame(surfaceID: scene.surfaceID)).x
        }
        return shown
    }

    private func tile(_ scene: Scene, _ tile: Tile) {
        scene.fixture.desktop.wayland.executeDeferredAction(
            kind: Self.tileAction, value: tile.rawValue)
        scene.client.pump(scene.fixture)
    }

    /// The color a client's answer to a resize draws, distinct from its first
    /// content so a capture tells the two apart.
    private static let answerColor: [UInt8] = [0xE0, 0x30, 0x50, 0xFF]

    /// Present a buffer at the size of the latest configure. One that arrives
    /// before the buffer has left asks for another.
    private func answer(
        _ scene: Scene, color: [UInt8] = Self.color, format: WlShmFormat = .xrgb8888
    ) throws {
        for _ in 0..<4 {
            let size = try #require(scene.configured())
            try scene.client.present(
                width: size.width, height: size.height, logicalWidth: size.width,
                logicalHeight: size.height, color: color, format: format)
            scene.client.pump(scene.fixture)
            if scene.client.outcome != .superseded { break }
        }
        #expect(scene.client.outcome == .committed)
    }

    private var author: (Scene) -> WindowSceneAuthor { { $0.fixture.desktop.sceneAuthor } }

    private func liveSnapshots(_ scene: Scene) -> Int {
        scene.fixture.desktop.resourceHost.snapshots.liveCount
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
        let shown = try startMoving(scene, from: 0)
        #expect(shown > 0 && shown < 960, "shows at x \(shown) mid-motion")
        #expect(scene.window.frame.x == 960)
        #expect(scene.window.frame.width == left.width && scene.window.frame.height == left.height)
        #expect(author(scene).isAnimating(surfaceID: scene.surfaceID))
        #expect(liveSnapshots(scene) == 0, "a move takes no snapshot")

        // Motion keeps submitting without another client commit.
        var frames = 0
        while author(scene).isAnimating(surfaceID: scene.surfaceID), frames < 120 {
            #expect(scene.fixture.presentFrame(), "frame \(frames) of the motion did not submit")
            frames += 1
        }
        #expect(!author(scene).isAnimating(surfaceID: scene.surfaceID))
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

    /// The commit answering a resize applies with the frame that asked for
    /// it, for an opaque client and a translucent one, whose content no
    /// snapshot hides: between the answer and the next latch neither the
    /// window's frame nor its content changes, and that latch changes both.
    @Test(arguments: [false, true])
    func gpuDRM_theAnsweringCommitAppliesWithItsFrame(translucent: Bool) throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        let before = scene.window.frame
        let content = scene.window.committedFrameSize()
        tile(scene, .left)
        scene.fixture.run(untilNanoseconds: scene.fixture.nowNs + 50_000_000)
        #expect(scene.window.frame == before, "the frame waits for the client")

        try answer(
            scene, color: translucent ? [0x50, 0x30, 0xE0, 0x80] : Self.answerColor,
            format: translucent ? .argb8888 : .xrgb8888)
        #expect(scene.window.frame == before, "the answer arrived between frames")
        #expect(
            scene.window.committedFrameSize() == content,
            "the answer waits for the latch that applies its frame")

        #expect(scene.fixture.presentFrame())
        let frame = scene.window.frame
        let committed = scene.window.committedFrameSize()
        #expect(frame.x == 0 && frame.height == 1080, "the latch applied the tile: \(frame)")
        #expect(
            frame.width == committed.w.rounded(.up)
                && frame.height == committed.h.rounded(.up),
            "the latch applied the answer with it: frame \(frame), content \(committed)")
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

    /// The frame the window shows at each refresh from a resizing tile until
    /// it rests, with the client answering the tile's configure `answerAfterNs`
    /// after it in `answerColor`, as a terminal that debounces its resizes
    /// does. Each refresh also records where the capture shows the window's
    /// content and how many content pixels fall outside its content rect.
    private func presentedPath(
        _ scene: Scene, _ tile: Tile, answerAfterNs: UInt64
    ) throws -> [ShownFrame] {
        try recordedPath(scene, [(0, .tile(tile)), (answerAfterNs, .answer)])
    }

    /// What a recorded path does at a moment of it.
    private enum PathStep {
        case tile(Tile)
        case answer
    }

    /// The window's content rect at every refresh from now until it rests,
    /// taking each of `steps` when its time from the start comes; each
    /// refresh records where the capture shows the content and how many
    /// content pixels fall outside the rect.
    private func recordedPath(
        _ scene: Scene, _ steps: [(atNs: UInt64, step: PathStep)]
    ) throws -> [ShownFrame] {
        let start = scene.fixture.nowNs
        var pending = steps.sorted { $0.atNs < $1.atNs }[...]
        var path: [ShownFrame] = []
        while path.count < 240 {
            while let next = pending.first, scene.fixture.nowNs >= start + next.atNs {
                pending.removeFirst()
                switch next.step {
                case .tile(let tile): self.tile(scene, tile)
                case .answer: try answer(scene, color: Self.answerColor)
                }
            }
            scene.client.pump(scene.fixture)
            if !scene.fixture.presentFrame() {
                scene.fixture.run(untilNanoseconds: scene.fixture.nowNs + 8_000_000)
                continue
            }
            var frame = try shown(scene)
            frame.at = scene.fixture.nowNs - start
            path.append(frame)
            if pending.isEmpty, !author(scene).isAnimating(surfaceID: scene.surfaceID) { break }
        }
        return path
    }

    /// The window's content rect as its presented frame puts it, and where
    /// the latest capture shows the content.
    private func shown(_ scene: Scene) throws -> ShownFrame {
        let presented = try #require(author(scene).presentedFrame(surfaceID: scene.surfaceID))
        let insets = scene.window.chromeInsets
        var frame = ShownFrame(
            x: presented.x + insets.left, y: presented.y + insets.top,
            width: presented.width - insets.horizontal, height: presented.height - insets.vertical)
        let capture = try #require(scene.fixture.capture(outputID: Self.outputID))
        (frame.content, _, frame.stray) = contentPixels(
            capture, within: frame, isContent: Self.isContent)
        return frame
    }

    /// Whether a pixel's blue, green, and red bytes are the window's first
    /// color, its answer's, or a blend of the two, as a dissolve shows them.
    private static func isContent(_ blue: UInt8, _ green: UInt8, _ red: UInt8) -> Bool {
        let value = [Double(blue), Double(green), Double(red)]
        let from = color.prefix(3).map(Double.init)
        let to = answerColor.prefix(3).map(Double.init)
        let t = (value[0] - from[0]) / (to[0] - from[0])
        guard t >= -0.05, t <= 1.05 else { return false }
        return (0..<3).allSatisfy { abs(value[$0] - (from[$0] + t * (to[$0] - from[$0]))) <= 8 }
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

    /// A tile that keeps the window's size slides its content with its frame
    /// at every refresh, never ahead of it.
    @Test func gpuDRM_aSameSizeMoveShowsItsContentOnTheFrameEveryRefresh() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        tile(scene, .topLeft)
        try answer(scene)
        settle(scene)
        let before = scene.window.frame
        let path = try recordedPath(scene, [(0, .tile(.topRight)), (30_000_000, .answer)])
        let after = scene.window.frame
        #expect(after.x == 960 && after.width == before.width)
        let described = path.map(\.description).joined(separator: "\n")
        #expect(path.count > 5, "the move presented \(path.count) frames")
        #expect(easesSmoothly(path, from: before, to: after), "the window jumped:\n\(described)")
        let filled = path.allSatisfy(\.contentFillsRect)
        #expect(filled, "content left the window's content rect:\n\(described)")
    }

    /// A tile that retargets a resizing slide midway carries the window from
    /// where it shows, its content on its frame at every refresh.
    @Test func gpuDRM_aRetargetMidSlideKeepsTheContentOnTheFrame() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        let path = try recordedPath(
            scene,
            [
                (0, .tile(.left)), (30_000_000, .answer), (120_000_000, .tile(.right)),
                (150_000_000, .answer),
            ])
        #expect(scene.window.frame.x == 960 && scene.window.frame.height == 1080)
        let described = path.map(\.description).joined(separator: "\n")
        let jumps = zip(path, path.dropFirst()).filter { a, b in
            max(abs(b.x - a.x), abs(b.y - a.y), abs(b.width - a.width), abs(b.height - a.height))
                > 400
        }
        #expect(jumps.isEmpty, "the window jumped:\n\(described)")
        let filled = path.allSatisfy(\.contentFillsRect)
        #expect(filled, "content left the window's content rect:\n\(described)")
    }

    /// Dragging a window's titlebar while a tile moves it stops the motion
    /// where the window shows; its frame then moves with the pointer at once.
    @Test func gpuDRM_aDragStopsTheMotionWhereTheWindowShows() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        tile(scene, .topLeft)
        try answer(scene)
        settle(scene)
        tile(scene, .topRight)
        _ = try startMoving(scene, from: 0)
        for _ in 0..<2 { #expect(scene.fixture.presentFrame()) }
        let shown = try #require(author(scene).presentedFrame(surfaceID: scene.surfaceID))
        #expect(shown.x > 0 && shown.x < 960)

        // The press lands mid-titlebar where the window shows. Where it is
        // going there is nothing to press yet.
        let titlebarY = shown.y + scene.window.chromeInsets.top / 2
        #expect(scene.window.chromeInsets.top > 12)
        let model = scene.window.frame
        movePointer(scene, toX: model.x + Double(model.width) - 20, y: titlebarY)
        button(scene, down: true)
        #expect(author(scene).isAnimating(surfaceID: scene.surfaceID))
        button(scene, down: false)
        let grabX = shown.x + shown.width / 2
        movePointer(scene, toX: grabX, y: titlebarY)
        button(scene, down: true)
        // Dragging a tiled window restores its floating size under the
        // pointer, which holds it mid-titlebar; from there the frame follows
        // the pointer exactly, at once.
        movePointer(scene, toX: grabX + 50, y: titlebarY + 30)
        #expect(!author(scene).isAnimating(surfaceID: scene.surfaceID))
        let start = scene.window.frame
        #expect(
            abs(start.x + start.width / 2 - (grabX + 50)) <= 1
                && abs(start.y - (shown.y + 30)) <= 1,
            "the pointer at \(grabX + 50) does not hold \(start) where it pressed")
        movePointer(scene, toX: grabX + 80, y: titlebarY + 70)
        #expect(
            scene.window.frame.x == start.x + 30 && scene.window.frame.y == start.y + 40,
            "from \(start) to \(scene.window.frame)")
        #expect(scene.fixture.presentFrame())
        #expect(!author(scene).isAnimating(surfaceID: scene.surfaceID))
        // Every refresh of the drag shows the content on the frame, the
        // restored floating size's buffer once the client answers it.
        try answer(scene)
        for step in 1...6 {
            movePointer(
                scene, toX: grabX + 80 + Double(step * 15),
                y: titlebarY + 70)
            scene.client.pump(scene.fixture)
            _ = scene.fixture.presentFrame()
            let drawn = try self.shown(scene)
            #expect(drawn.contentFillsRect, "drag step \(step): \(drawn)")
        }
        button(scene, down: false)
    }

    /// An interactive resize changes the frame only when the client's buffer
    /// at the new size latches, so it never shows content stretched off its
    /// size.
    @Test func gpuDRM_anInteractiveResizeNeverShowsStretchedContent() throws {
        let scene = try scene()
        defer { scene.client.close(fixture: scene.fixture) }
        let frame = scene.window.frame
        let edgeX = frame.x + frame.width + 2
        let midY = frame.y + frame.height / 2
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
                scene.window.frame.width == committed.w.rounded(.up),
                "step \(step): frame \(scene.window.frame.width) over content \(committed.w)")
            grew = grew || scene.window.frame.width > frame.width
        }
        // A renderer still busy with an earlier frame draws none of the steps.
        // The size the client answered last shows once it is free.
        let deadline = ContinuousClock.now + .seconds(10)
        while !grew, ContinuousClock.now < deadline {
            scene.client.pump(scene.fixture)
            scene.fixture.presentFrame()
            grew = scene.window.frame.width > frame.width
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
        guard let variable = unsafe getenv("BITMEADOW_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "BITMEADOW_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        return node
    }
}
#endif
