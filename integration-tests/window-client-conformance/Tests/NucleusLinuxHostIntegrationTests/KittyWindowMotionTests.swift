#if os(Linux)
import Glibc
import NucleusCompositorRenderRuntime
import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusCompositorWindowScene
import NucleusRenderServerTestSupport
import NucleusRenderer
import Testing

/// Window motion with a real terminal as the client: kitty, which the Linux
/// role installs, draws with EGL on the lane's GPU, and answers a resize on
/// its own schedule, debouncing its redraws. The compositor serves it in
/// real time. kitty draws its whole window in one color, so at every refresh
/// the capture shows exactly where the window's content is, and any copy of
/// it outside the window's content rect.
@MainActor
@Suite(.serialized)
struct KittyWindowMotionTests {
    private static let kitty = "/usr/bin/kitty"
    private static let outputID: UInt64 = 7
    private static let title = "kitty-motion"
    private static let tileAction: UInt8 = 6
    /// kitty's one color, #E09030, as the capture's BGRA bytes hold it.
    private static let color: [UInt8] = [0x30, 0x90, 0xE0]

    private enum Tile: UInt32 {
        case left = 1, right = 2, topLeft = 5, topRight = 6
    }

    /// A fixture with one 1920×1080 output and kitty's window, shown and
    /// settled.
    @MainActor private struct Scene {
        let fixture: WaylandRouterTestFixture
        let kitty: SpawnedClient
        let window: Window
        let surfaceID: UInt64

        var author: WindowSceneAuthor { fixture.desktop.sceneAuthor }
    }

    private func scene() throws -> Scene {
        guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        try #require(unsafe access(Self.kitty, X_OK) == 0, "the role installs kitty")
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 1920, pixelHeight: 1080)
                ]))
        let home = try temporaryDirectory()
        let color = "#E09030"
        let kitty = try SpawnedClient(
            fixture: fixture, path: Self.kitty,
            arguments: [
                "--config", "NONE", "--title", Self.title,
                "-o", "linux_display_server=wayland",
                "-o", "background=\(color)", "-o", "foreground=\(color)",
                "-o", "cursor=\(color)", "-o", "cursor_text_color=\(color)",
                "-o", "window_padding_width=0", "-o", "confirm_os_window_close=0",
                "-o", "update_check_interval=0",
                "sh", "-c", "exec sleep 600",
            ],
            environment: [
                "HOME=\(home)", "XDG_RUNTIME_DIR=\(home)", "XDG_CONFIG_HOME=\(home)/config",
                "XDG_CACHE_HOME=\(home)/cache", "KITTY_CONFIG_DIRECTORY=\(home)/config",
                "KITTY_CACHE_DIRECTORY=\(home)/cache",
            ])
        var window: Window?
        try serve(fixture, kitty, forNs: 20_000_000_000) {
            window = fixture.desktop.server.windows.windows.first { $0.title == Self.title }
            return window.map { $0.committedBufferSize.w > 0 } ?? false
        }
        let shown = try #require(window, "kitty showed no window:\n\(kitty.finish())")
        try #require(shown.committedBufferSize.w > 0, "kitty drew nothing:\n\(kitty.finish())")
        let scene = Scene(
            fixture: fixture, kitty: kitty, window: shown,
            surfaceID: UInt64(shown.surfaceObjectId))
        try serve(fixture, kitty, forNs: 1_000_000_000) { false }
        return scene
    }

    /// Serve kitty and the outputs in real time until `done` holds or
    /// `forNs` passes, running `frame` after each refresh an output
    /// submitted.
    private func serve(
        _ fixture: WaylandRouterTestFixture, _ kitty: SpawnedClient, forNs: UInt64,
        frame: () throws -> Void = {}, until done: () -> Bool
    ) throws {
        let deadline = monotonicNanoseconds() + forNs
        while !done(), kitty.exitStatus == nil, monotonicNanoseconds() < deadline {
            fixture.runtime.dispatchClientsNonBlocking()
            if fixture.serveFrames() {
                try frame()
            } else {
                usleep(1_000)
            }
            kitty.poll()
        }
    }

    private func temporaryDirectory() throws -> String {
        let base = unsafe getenv("TMPDIR").map { unsafe String(cString: $0) } ?? "/tmp"
        var template = Array("\(base)/nucleus-kitty-XXXXXX".utf8CString)
        let made = template.withUnsafeMutableBufferPointer { unsafe mkdtemp($0.baseAddress!) }
        try #require(unsafe made != nil, "mkdtemp failed: \(errno)")
        return String(decoding: template.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The content rect the window showed at each refresh from `tile` until
    /// its motion rested, with where the capture shows kitty's color.
    private func presentedPath(_ scene: Scene, _ tile: Tile) throws -> [ShownFrame] {
        let start = monotonicNanoseconds()
        scene.fixture.desktop.wayland.executeDeferredAction(
            kind: Self.tileAction, value: tile.rawValue)
        var path: [ShownFrame] = []
        var resting = 0
        try serve(
            scene.fixture, scene.kitty, forNs: 4_000_000_000,
            frame: {
                let shown = try #require(scene.author.presentedFrame(surfaceID: scene.surfaceID))
                let insets = scene.window.chromeInsets
                var frame = ShownFrame(
                    x: shown.x + insets.left, y: shown.y + insets.top,
                    width: shown.width - insets.horizontal,
                    height: shown.height - insets.vertical)
                let capture = try #require(scene.fixture.capture(outputID: Self.outputID))
                (frame.content, frame.stray) = contentPixels(
                    capture, within: frame, isContent: Self.isKitty)
                frame.at = monotonicNanoseconds() - start
                path.append(frame)
                // A resize can wait on kitty past its timeout, and kitty's
                // late answer dissolves in: the path ends once the window has
                // rested for ten refreshes and a second and a half has passed.
                let moving = scene.author.isAnimating(surfaceID: scene.surfaceID)
                resting = moving || frame.at < 1_500_000_000 ? 0 : resting + 1
            },
            until: { resting >= 10 })
        return path
    }

    /// The longest time between two refreshes while the window moved: from
    /// the first refresh that left its starting rect to the first that shows
    /// its final one. The wait for kitty's answer before the motion starts is
    /// not part of it. Served in real time, frames can come a few refreshes
    /// apart on a loaded machine; a motion that stops for a layout
    /// transaction's timer stalls for most of its 150 ms timeout.
    private func longestGapWhileMoving(_ path: [ShownFrame]) -> UInt64 {
        guard let first = path.first, let last = path.last else { return 0 }
        func same(_ a: ShownFrame, _ b: ShownFrame) -> Bool {
            abs(a.x - b.x) <= 0.5 && abs(a.y - b.y) <= 0.5 && abs(a.width - b.width) <= 0.5
                && abs(a.height - b.height) <= 0.5
        }
        guard let start = path.firstIndex(where: { !same($0, first) }) else { return 0 }
        let end = path[start...].firstIndex { same($0, last) } ?? path.count - 1
        let span = path[(start - 1)...end]
        return zip(span, span.dropFirst()).map { $1.at - $0.at }.max() ?? 0
    }

    private static func isKitty(_ blue: UInt8, _ green: UInt8, _ red: UInt8) -> Bool {
        abs(Int(blue) - Int(color[0])) <= 8 && abs(Int(green) - Int(color[1])) <= 8
            && abs(Int(red) - Int(color[2])) <= 8
    }

    /// Tiles that resize and move kitty's window: once the window starts
    /// moving it presents at every refresh until it arrives, never stopping
    /// to jump ahead later, and kitty's content fills the window's content
    /// rect at every refresh, with no stale copy of it anywhere else.
    @Test func gpuDRM_kittyTilesThatResizeEaseWithItsContentInPlace() throws {
        let scene = try scene()
        defer {
            scene.kitty.terminate()
            _ = scene.kitty.finish()
        }
        for tile in [Tile.left, .topRight, .left, .right] {
            let before = scene.window.frame
            let path = try presentedPath(scene, tile)
            let after = scene.window.frame
            let described = path.map(\.description).joined(separator: "\n")
            let filled = path.allSatisfy(\.contentFillsRect)
            let gap = longestGapWhileMoving(path)
            #expect(
                gap < 90_000_000,
                "\(tile) from \(before) to \(after) stalled \(gap / 1_000_000)ms mid-motion:\n\(described)"
            )
            #expect(
                filled, "\(tile) from \(before) to \(after) left the content rect:\n\(described)")
        }
    }
}
#endif
