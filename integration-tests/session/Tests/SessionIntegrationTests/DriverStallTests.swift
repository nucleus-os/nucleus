import ControlProtocol
import Glibc
import IPCTransportC
import SessionTestSupport
import Testing
import WaylandTestSupport

/// A panel in a corner of the screen whose client repaints its whole 4K image
/// again and again. Every image is one color and fills the panel, so the work
/// is the compositor's alone and the screen never changes.
@MainActor
private final class StagingChurn {
    /// The layer shell's names of the edges a panel keeps to.
    enum Corner: UInt32 {
        case bottomLeft = 6
        case bottomRight = 10
    }

    enum Images {
        /// Each takes the staging an earlier one gave back.
        case equal
        /// Each has a row more than the one before, so the compositor has no
        /// staging it fits in. It has to allocate some, and free what the
        /// earlier ones used.
        case growing
    }

    /// How many images one round commits.
    static let perRound = 2

    private static let side = (width: 320, height: 180)
    private static let width = 3840
    private static let firstHeight = 2160
    private static let ink: UInt32 = 0xff_30_30_30

    private let peer: WaylandSocketPeer
    private let memory: OwnedTestFD
    private let images: Images
    private var height = firstHeight
    private var globals: [(name: UInt32, interface: String, version: UInt32)] = []
    /// The buffers the compositor has yet to copy and let go.
    private var lent: Set<UInt32> = []
    private var configured = false
    private var answered = false
    private let registry: UInt32 = 2
    private let sync: UInt32 = 3
    private let surface: UInt32 = 7
    private let role: UInt32 = 8
    private let pool: UInt32 = 10

    /// Room for `rounds` rounds of images, which all show the same memory.
    init(_ session: TestSession, _ images: Images, rounds: Int, corner: Corner) throws {
        self.images = images
        peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
        let fd = unsafe bitmeadow_ipc_memfd("bitmeadow-staging-churn")
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        memory = OwnedTestFD(fd)
        let rows = Self.firstHeight + (images == .growing ? rounds * Self.perRound : 0)
        let pixels = [UInt32](repeating: Self.ink, count: Self.width * rows)
        let written = pixels.withUnsafeBytes { unsafe pwrite(fd, $0.baseAddress, $0.count, 0) }
        try #require(written == pixels.count * 4)

        var start = WireBuilder()
        start.message(object: 1, opcode: 1) { $0.newId(registry) }
        start.message(object: 1, opcode: 0) { $0.newId(sync) }
        try send(start)
        try serve { answered }

        let compositor: UInt32 = 3
        let shm: UInt32 = 4
        let layerShell: UInt32 = 5
        let viewporter: UInt32 = 6
        let viewport: UInt32 = 9
        var setup = WireBuilder()
        for (interface, id) in [
            ("wl_compositor", compositor), ("wl_shm", shm), ("zwlr_layer_shell_v1", layerShell),
            ("wp_viewporter", viewporter),
        ] {
            let global = try #require(globals.first { $0.interface == interface })
            setup.message(object: registry, opcode: 0) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(min(global.version, 4))
                $0.newId(id)
            }
        }
        setup.message(object: compositor, opcode: 0) { $0.newId(surface) }
        setup.message(object: layerShell, opcode: 0) {
            $0.newId(role)
            $0.object(surface)
            $0.object(0)
            $0.uint(3)  // the overlay layer
            $0.string("staging-churn")
        }
        setup.message(object: role, opcode: 0) {
            $0.uint(UInt32(Self.side.width))
            $0.uint(UInt32(Self.side.height))
        }
        setup.message(object: role, opcode: 1) { $0.uint(corner.rawValue) }
        setup.message(object: viewporter, opcode: 1) {
            $0.newId(viewport)
            $0.object(surface)
        }
        setup.message(object: viewport, opcode: 2) {
            $0.int(Int32(Self.side.width))
            $0.int(Int32(Self.side.height))
        }
        setup.message(object: surface, opcode: 6) { _ in }
        setup.message(object: shm, opcode: 0) {
            $0.newId(pool)
            $0.int(Int32(written))
        }
        try peer.send(setup, fds: memory)
        try serve { configured }
    }

    /// Commit a round of images, one after the other, and wait for none.
    func begin() throws {
        try #require(lent.isEmpty, "the images of the last round are still being read")
        var commits = WireBuilder()
        for index in 0..<Self.perRound {
            let buffer = pool + 1 + UInt32(index)
            if images == .growing { height += 1 }
            commits.message(object: pool, opcode: 0) {
                $0.newId(buffer)
                $0.int(0)
                $0.int(Int32(Self.width))
                $0.int(Int32(height))
                $0.int(Int32(Self.width * 4))
                $0.uint(1)  // XRGB8888
            }
            commits.message(object: surface, opcode: 1) {
                $0.object(buffer)
                $0.int(0)
                $0.int(0)
            }
            commits.message(object: surface, opcode: 9) {
                $0.int(0)
                $0.int(0)
                $0.int(Int32(Self.width))
                $0.int(Int32(height))
            }
            commits.message(object: surface, opcode: 6) { _ in }
            lent.insert(buffer)
        }
        try send(commits)
    }

    /// Wait until the compositor copied every image of the round.
    func finish() throws { try serve { lent.isEmpty } }

    private func send(_ requests: WireBuilder) throws {
        guard peer.send(requests) else { throw TestSessionFailure("Wayland peer send failed") }
    }

    private func serve(until done: () -> Bool) throws {
        let end = monotonicNS() + 10_000_000_000
        while !done() {
            let now = monotonicNS()
            guard now < end else {
                throw TestSessionFailure("the compositor still reads buffers \(lent.sorted())")
            }
            try peer.waitReadable(milliseconds: Int32((end - now + 999_999) / 1_000_000))
            for message in try peer.readAvailable().messages { try handle(message) }
        }
    }

    private func handle(_ message: WireMessage) throws {
        switch (message.objectId, message.opcode) {
        case (1, 0):
            throw TestSessionFailure(
                "Wayland error \(message.u32(0)).\(message.u32(4)) \(message.string(8) ?? "")")
        case (1, 1):
            // The server deleted an ID, which can name the next object.
            if message.u32(0) == sync { answered = true }
            lent.remove(message.u32(0))
        case (registry, 0):
            if let global = message.registryGlobal() { globals.append(global) }
        case (role, 0):
            var acknowledge = WireBuilder()
            acknowledge.message(object: role, opcode: 6) { $0.uint(message.u32(0)) }
            try send(acknowledge)
            configured = true
        case (role, 1):
            throw TestSessionFailure("the session closed the panel")
        case (_, 0) where lent.contains(message.objectId):
            var destroy = WireBuilder()
            destroy.message(object: message.objectId, opcode: 0) { _ in }
            try send(destroy)
        default: break
        }
    }
}

extension SessionTests {
    /// The renderer's thread allocates, fills and frees large images in the
    /// GPU's driver, which the desktop and the display call too. A virtual
    /// display shows that every key, request and frame is still served. The
    /// machine's own display measures how long each takes, and a trace of it
    /// shows what the driver made whom wait for.
    @MainActor @Suite
    struct DriverStallTests {
        @Test func stagingWorkHoldsUpNeitherInputNorRequestsNorFlips() async throws {
            try await TestSession.run { session in
                let pairs = TestSession.measures ? 20 : 2
                let rounds = 25
                let growing = try StagingChurn(
                    session, .growing, rounds: pairs * rounds, corner: .bottomLeft)
                let equal = try StagingChurn(
                    session, .equal, rounds: pairs * rounds, corner: .bottomRight)
                let client = try DeliveryClient(
                    session, width: 480, height: 300, verifyPixels: true)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                for pair in 0..<pairs {
                    for loaded in [pair.isMultiple(of: 2), !pair.isMultiple(of: 2)] {
                        let before = try #require(
                            try session.frames().first { $0.output == output })
                        let start = monotonicNS()
                        var samples: [[UInt64]] = []
                        for _ in 0..<rounds {
                            if loaded {
                                try growing.begin()
                                try equal.begin()
                            }
                            let key = try client.input(session)
                            let reply = try client.request()
                            let present = try client.present()
                            samples.append([
                                key, reply, present,
                                client.lastPresentation - client.lastInputStart,
                            ])
                            if loaded {
                                try growing.finish()
                                try equal.finish()
                            }
                        }
                        let end = monotonicNS()
                        _ = try client.capture(window.frame, fullOutput: false)
                        let after = try #require(
                            try session.frames().first { $0.output == output })
                        TestSession.report(
                            "Driver stall pair=\(pair) loaded=\(loaded) start=\(start) end=\(end) presented=\(after.presentedFrames - before.presentedFrames) missed=\(after.missedDeadlines - before.missedDeadlines) refresh_ns=\(after.refreshNanoseconds) key-reply-present-response ns=\(samples)"
                        )
                    }
                }
                try reportCompositorUsage(session)
            }
        }
    }
}
