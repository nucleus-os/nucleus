#if os(Linux)
import Glibc
import NucleusCompositorRenderRuntime
import NucleusCompositorServer
import NucleusConfig
import NucleusRenderServerTestSupport
import NucleusRenderer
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

        let window = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == "shm-fractional" })
        // Where the compositor shows the window, without its titlebar.
        let shown = window.targetRenderRect()
        let content = window.contentRect(
            forFrameRect: WindowRect(
                x: shown.x, y: shown.y, width: UInt32(shown.w), height: UInt32(shown.h)))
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
        fixture.desktop.collectFrameDemand()
        #expect(display.clock.isIdle)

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
        #expect(display.clock.missedFrames == 0)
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

private enum ShmClientFailure: Error { case mapping }

/// An in-process client with one xdg_toplevel presenting wl_shm buffers.
@MainActor
@safe private final class ShmClient {
    let connection: NucleusDesktopConnection
    let window: NucleusDesktopWindow
    private var pool: WaylandProxy<WlShmPoolClient>?
    private var buffer: WaylandProxy<WlBufferClient>?

    init(fixture: WaylandRouterTestFixture) throws {
        var sockets: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue) | O_NONBLOCK | Int32(SOCK_CLOEXEC.rawValue),
                0, &sockets) == 0)
        try #require(fixture.runtime.attachClient(fileDescriptor: sockets[0]))
        connection = try #require(
            NucleusDesktopConnection(connectedFileDescriptor: sockets[1]))
        for _ in 0..<32 {
            _ = Self.read(connection)
            fixture.runtime.dispatchClientsNonBlocking()
        }
        window = try connection.createWindow(
            configuration: NucleusDesktopWindowConfiguration(
                title: "shm-fractional", applicationID: "dev.nucleus.shm-fractional"))
    }

    /// Fill a `width` × `height` XRGB8888 buffer with `color` (BGRA bytes),
    /// attach it at `logicalWidth` × `logicalHeight`, and commit.
    func present(
        width: Int32, height: Int32, logicalWidth: Int32, logicalHeight: Int32,
        color: [UInt8]
    ) throws {
        let shm = try #require(connection.shm)
        let stride = width * 4
        let size = Int(stride * height)
        let descriptor = unsafe memfd_create("shm-fractional", UInt32(MFD_CLOEXEC))
        try #require(descriptor >= 0)
        try #require(ftruncate(descriptor, off_t(size)) == 0)
        guard
            let mapping = unsafe mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0),
            unsafe mapping != MAP_FAILED
        else { throw ShmClientFailure.mapping }
        let bytes = unsafe mapping.bindMemory(to: UInt8.self, capacity: size)
        for index in 0..<(size / 4) {
            for channel in 0..<4 { unsafe bytes[index * 4 + channel] = color[channel] }
        }
        unsafe munmap(mapping, size)
        let pool = try shm.createPool(
            fd: WaylandClientOwnedFileDescriptor(descriptor), size: Int32(size))
        let buffer = try pool.createBuffer(
            offset: 0, width: width, height: height, stride: stride, format: .xrgb8888)
        self.pool = pool
        self.buffer = buffer
        try window.setDestinationSize(width: logicalWidth, height: logicalHeight)
        try window.surface.attach(buffer: buffer, x: 0, y: 0)
        try window.surface.damageBuffer(x: 0, y: 0, width: width, height: height)
        try window.surface.commit()
    }

    func pump(_ fixture: WaylandRouterTestFixture, until done: () -> Bool = { false }) {
        for _ in 0..<64 {
            _ = Self.read(connection)
            fixture.runtime.dispatchClientsNonBlocking()
            _ = Self.read(connection)
            if done() { return }
        }
    }

    func close(fixture: WaylandRouterTestFixture) {
        try? buffer?.destroy()
        try? pool?.destroy()
        window.close()
        pump(fixture)
    }

    private static func read(_ connection: NucleusDesktopConnection) -> Int32 {
        guard let preparation = connection.prepareRead() else { return -1 }
        if connection.flush() < 0, errno != EAGAIN {
            preparation.read.cancel()
            return -1
        }
        var descriptor = pollfd(fd: connection.fd, events: Int16(POLLIN), revents: 0)
        let readable = unsafe poll(&descriptor, 1, 0) > 0 && descriptor.revents & Int16(POLLIN) != 0
        return preparation.read.complete(readable: readable)
    }
}
#endif
