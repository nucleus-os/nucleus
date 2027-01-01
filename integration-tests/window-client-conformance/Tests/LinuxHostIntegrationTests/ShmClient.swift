#if os(Linux)
import Glibc
import BitmeadowPresentation
import BitmeadowSynchronization
import RenderServerTestSupport
import BitmeadowWindowClientContracts
import BitmeadowWindowClientWayland
import Testing
import WaylandClient
import WaylandClientDispatch
import WaylandProtocolTypes

enum ShmClientFailure: Error { case mapping }

/// An in-process client with one xdg_toplevel presenting wl_shm buffers.
@MainActor
@safe final class ShmClient {
    let connection: BitmeadowDesktopConnection
    let window: BitmeadowDesktopWindow
    private var clock: BitmeadowSurfaceFrameClock?
    private var endpoint: WaylandRenderEndpoint?
    private let events = Lock<[(UInt, WaylandRenderEvent)]>([])

    func startClock(_ presentation: WaylandProxy<WpPresentationClient>)
        -> BitmeadowSurfaceFrameClock
    {
        let surface = WaylandRenderReference(window.surface)
        let endpoint = WaylandRenderEndpoint(surface: surface) { [events] id, event in
            events.withLock { $0.append((id, event)) }
        }
        self.endpoint = endpoint
        let clock = BitmeadowSurfaceFrameClock(
            surface: endpoint.borrow(surface),
            presentation: endpoint.borrow(.init(presentation)))
        self.clock = clock
        return clock
    }
    /// Each surface's last pool and buffer, kept alive while it shows them.
    private var buffers:
        [ObjectIdentifier: (WaylandProxy<WlShmPoolClient>, WaylandProxy<WlBufferClient>)] = [:]
    /// What became of the last commit; nil until that is known. A configure
    /// that arrives before the commit has left supersedes it, and the client
    /// has to draw again.
    private(set) var outcome: WaylandCommitOutcome?

    init(fixture: WaylandRouterTestFixture, title: String = "shm-fractional") throws {
        var sockets: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue) | O_NONBLOCK | Int32(SOCK_CLOEXEC.rawValue),
                0, &sockets) == 0)
        try #require(fixture.runtime.attachClient(fileDescriptor: sockets[0]))
        connection = try #require(
            BitmeadowDesktopConnection(connectedFileDescriptor: sockets[1]))
        for _ in 0..<2 {
            try #require(Self.roundTrip(connection, fixture))
        }
        window = try connection.createWindow(
            configuration: BitmeadowDesktopWindowConfiguration(
                title: title, applicationID: "cloud.bitmeadow.\(title)"))
    }

    /// Fill a `width` × `height` buffer of `format` (XRGB8888, or ARGB8888
    /// for a translucent one) with `color` (BGRA bytes), attach it at
    /// `logicalWidth` × `logicalHeight`, and commit.
    func present(
        width: Int32, height: Int32, logicalWidth: Int32, logicalHeight: Int32,
        color: [UInt8], format: WlShmFormat = .xrgb8888
    ) throws {
        try present(
            width: width, height: height, logicalWidth: logicalWidth,
            logicalHeight: logicalHeight, format: format, pixel: { _, _ in color })
    }

    /// Fill a `width` × `height` buffer with `pixel(x, y)` (BGRA bytes) per
    /// buffer pixel, attach it at `logicalWidth` × `logicalHeight`, and
    /// commit.
    func present(
        width: Int32, height: Int32, logicalWidth: Int32, logicalHeight: Int32,
        format: WlShmFormat = .xrgb8888, pixel: (Int, Int) -> [UInt8]
    ) throws {
        try present(
            on: window.surface, width: width, height: height, format: format,
            showAtLogicalSize: {
                try window.setDestinationSize(width: logicalWidth, height: logicalHeight)
            },
            pixel: pixel)
    }

    /// Fill a `width` × `height` buffer with `pixel(x, y)` (BGRA bytes),
    /// attach it to `surface` after `showAtLogicalSize` sets the size it
    /// shows at, and commit.
    func present(
        on surface: WaylandProxy<WlSurfaceClient>, width: Int32, height: Int32,
        format: WlShmFormat = .xrgb8888, showAtLogicalSize: () throws -> Void,
        pixel: (Int, Int) -> [UInt8]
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
        for y in 0..<Int(height) {
            for x in 0..<Int(width) {
                let color = pixel(x, y)
                let index = y * Int(width) + x
                for channel in 0..<4 { unsafe bytes[index * 4 + channel] = color[channel] }
            }
        }
        unsafe munmap(mapping, size)
        let pool = try shm.createPool(
            fd: WaylandClientOwnedFileDescriptor(descriptor), size: Int32(size))
        let buffer = try pool.createBuffer(
            offset: 0, width: width, height: height, stride: stride, format: format)
        buffers[ObjectIdentifier(surface)] = (pool, buffer)
        try showAtLogicalSize()
        let permit = try #require(surface.presentationPermit)
        func encode() throws(WaylandProxyError) {
            try surface.attach(buffer: buffer, x: 0, y: 0)
            try surface.damageBuffer(x: 0, y: 0, width: width, height: height)
        }
        outcome = nil
        let completion: @MainActor (WaylandCommitOutcome) -> Void = { [weak self] in
            self?.outcome = $0
        }
        if let clock, let endpoint, surface === window.surface {
            let use = BitmeadowSurfaceUse(bufferID: buffer.identity, releasePoint: 0)
            let image = endpoint.borrow(WaylandRenderReference(buffer))
            try clock.commit(
                try #require(surface.renderState), use: use, target: FrameTarget.immediate(0),
                completion: completion
            ) { () throws(WaylandProxyError) in
                try clock.surface.attach(buffer: image, x: 0, y: 0)
                try clock.surface.damageBuffer(x: 0, y: 0, width: width, height: height)
            }
        } else {
            try surface.submit(permit, completion: completion, encode)
        }
    }

    func pump(_ fixture: WaylandRouterTestFixture, until done: () -> Bool = { false }) {
        let deadline = ContinuousClock.now + .seconds(3)
        guard Self.roundTrip(connection, fixture) else { return }
        for _ in 0..<64 {
            _ = connection.dispatchEvents()
            fixture.dispatchClients()
            while fixture.runtime.hasPendingStorage && ContinuousClock.now < deadline {
                usleep(100)
                fixture.dispatchClients()
            }
            _ = connection.dispatchEvents()
            let batch = events.withLock { current in
                defer { current.removeAll() }
                return current
            }
            for (id, event) in batch { clock?.receive(id, event) }
            if done() { return }
        }
    }

    func close(fixture: WaylandRouterTestFixture) {
        for (pool, buffer) in buffers.values {
            try? buffer.destroy()
            try? pool.destroy()
        }
        buffers = [:]
        window.close()
        pump(fixture)
    }

    /// Drive the same-actor server through an ordered barrier. A poll
    /// timeout only gives the peer another chance to service requests.
    private static func roundTrip(
        _ connection: BitmeadowDesktopConnection, _ fixture: WaylandRouterTestFixture
    ) -> Bool {
        guard let barrier: WaylandSync = try? connection.synchronize() else { return false }
        let deadline = ContinuousClock.now + .seconds(5)
        while barrier.result == .pending, ContinuousClock.now < deadline {
            fixture.dispatchClients()
            var descriptor = pollfd(fd: connection.eventFD, events: Int16(POLLIN), revents: 0)
            guard unsafe poll(&descriptor, 1, 1) >= 0, connection.dispatchEvents() >= 0 else {
                return false
            }
        }
        return barrier.result == .completed
    }
}
#endif
