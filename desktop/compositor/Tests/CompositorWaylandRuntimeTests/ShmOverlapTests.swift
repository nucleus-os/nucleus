import Dispatch
import Glibc
import CompositorServer
import CompositorServerTypes
import LinuxPrimitives
import Testing
import WaylandServerDispatch
import WaylandTestSupport
@testable import WaylandServer
@testable import CompositorWaylandRuntime

private final class Readback: RenderFrameCopyPixels {
    let width = 1
    let height = 2
    let rowBytes = 8
    let gate: DispatchSemaphore?
    init(gate: DispatchSemaphore? = nil) { self.gate = gate }

    func withRows(_ body: (borrowing Span<UInt8>) -> Bool) -> Bool {
        if let gate, gate.wait(timeout: .now() + 5) != .success { return false }
        // No trailing padding after the last row.
        let bytes: [UInt8] = [1, 2, 3, 4, 99, 99, 99, 99, 5, 6, 7, 8]
        return body(bytes.span)
    }

    func copy(into destination: UnsafeMutableRawBufferPointer, stride: Int) -> Bool {
        Issue.record("Swift capture copied through a mapping")
        return false
    }
}

extension WaylandProtocolConformanceTests {
    @MainActor private final class Storage {
        let scheduler: WaylandScheduler
        let workers: ShmWorkers
        let accounts = WaylandAccounts(parent: WaylandAccounts())
        let fd: Int32
        let owner: WaylandShmBuffer
        let reference: WaylandResourceReference<WlBufferServer>
        let client: WaylandTestClient
        let router: BitmeadowWaylandRouter
        let compositor: WlCompositor

        init(_ suite: WaylandProtocolConformanceTests, height: Int32 = 2) throws {
            let scheduler = try #require(WaylandScheduler())
            self.scheduler = scheduler
            let workers = try #require(scheduler.shmWorkers())
            self.workers = workers
            let descriptor = unsafe memfd_create("overlap", UInt32(MFD_CLOEXEC | MFD_ALLOW_SEALING))
            try #require(descriptor >= 0)
            fd = descriptor
            let pool = try ShmPool(
                accounts: accounts, descriptor: WaylandOwnedFileDescriptor(descriptor),
                size: 12 * height)
            try #require(ftruncate(descriptor, 12 * Int(height)) == 0)
            let buffer = try ShmBuffer(
                pool: pool, format: 1, offset: 0, width: 1, height: height, stride: 12)
            owner = WaylandShmBuffer(buffer, workers: workers) { _ in }

            // Use the library peer for wire identity only. The retained
            // Swift owner above supplies the bytes, layout and worker stream.
            let router = try #require(BitmeadowWaylandRouter())
            self.router = router
            let compositor = suite.graph.compositor()
            self.compositor = compositor
            compositor.register(in: router)
            let peer = try #require(WaylandTestClient(display: router.display))
            client = peer
            let globals = peer.globals()
            var setup = WireBuilder()
            try suite.bind(&setup, "wl_shm", 3, globals)
            try suite.bind(&setup, "wl_compositor", 4, globals)
            let wire = try suite.appendShmBuffer(
                &setup, shmId: 3, poolId: 5, bufId: 6,
                width: 1, height: height, stride: 4, format: 1)
            setup.message(object: 4, opcode: 0) { $0.newId(7) }
            setup.message(object: 7, opcode: 1) {
                $0.object(6); $0.int(0); $0.int(0)
            }
            setup.message(object: 7, opcode: 6) { _ in }
            try peer.send(setup, fds: wire)
            peer.pump()
            let original = try #require(surface(in: compositor, withWireObjectID: 7)?.currentBuffer)
            reference = WaylandResourceReference<WlBufferServer>(original.key, retaining: owner)
        }

        func drain() throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while accounts.used[.operations] > 0 && ContinuousClock.now < deadline {
                try scheduler.dispatch()
                usleep(100)
            }
            try #require(accounts.used[.operations] == 0)
        }

        func bytes() throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 24)
            let count = unsafe pread(fd, &bytes, 24, 0)
            try #require(count == 24)
            return bytes
        }
    }

    @Test func committedChildStartsReadingBeforeParentAndWaitsForPriorWrite() throws {
        let storage = try Storage(self)
        let compositor = storage.compositor
        let root = graph.surface(compositor: compositor, stableObjectId: 31)
        let child = graph.surface(compositor: compositor, stableObjectId: 32)
        let independent = graph.surface(compositor: compositor, stableObjectId: 33)
        try #require(child.claimSubsurfaceRole())
        child.attachAsSubsurface(to: root)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let earlier = Readback(gate: gate)
        var finished = false
        let cancel = storage.owner.write(
            width: 1, height: 2, sourceStride: earlier.rowBytes,
            rows: { earlier.withRows($0) }, finished: { finished = $0 })
        try #require(cancel != nil)
        child.attach(buffer: storage.reference, x: 0, y: 0)
        let first = child.commit()
        #expect(storage.accounts.used[.operations] == 2)
        child.setBufferScale(1)
        let second = child.commit()
        #expect(second != first)
        #expect(storage.accounts.used[.operations] == 2)
        root.commit()
        let last = root.commit()
        let other = independent.commit()
        #expect(independent.currentCommitID == other)
        #expect(root.contentQueue.count == 2)
        #expect(child.currentShmSnapshot == nil)
        #expect(!finished)
        gate.signal()
        try storage.drain()
        #expect(finished)
        #expect(root.currentCommitID == last)
        #expect(child.currentCommitID == second)
        #expect(root.contentQueue.isEmpty)
        let snapshot = try #require(child.currentShmSnapshot)
        #expect(snapshot.withPixels { $0[12] } == 5)
        #expect(child.committedCursorImage()?.pixels == [1, 2, 3, 255, 5, 6, 7, 255])
    }

    @Test func synchronizedReplacementRepairsAllInterveningRows() throws {
        let storage = try Storage(self, height: 8)
        let parent = graph.surface(compositor: storage.compositor, stableObjectId: 31)
        let child = graph.surface(compositor: storage.compositor, stableObjectId: 32)
        try #require(child.claimSubsurfaceRole())
        child.attachAsSubsurface(to: parent)
        func replace(_ row: Int, surface: Bool) throws {
            var value = UInt8(row + 1)
            let count = unsafe pwrite(storage.fd, &value, 1, row * 12)
            try #require(count == 1)
            child.attach(buffer: storage.reference, x: 0, y: 0)
            let rect = WlRect(x: 0, y: Int32(row), width: 1, height: 1)
            if surface { child.addSurfaceDamage(rect) } else { child.addBufferDamage(rect) }
            child.commit()
            try storage.drain()
        }
        try replace(0, surface: false)
        try replace(3, surface: true)
        try replace(7, surface: false)
        #expect(child.currentShmSnapshot == nil)
        parent.commit()
        let image = try #require(child.currentShmSnapshot)
        #expect(image.bytesRead == 8)
        let pixels = image.withPixels { span in (0..<8).map { span[$0 * 12] } }
        #expect(pixels == [1, 0, 0, 4, 0, 0, 0, 8])
        child.setPendingViewportDestination(WlSize(width: 1, height: 4))
        try replace(1, surface: false)
        parent.commit()
        #expect(child.currentShmSnapshot?.bytesRead == 32)
    }

    @Test func failedChildReadDiscardsTheWholeUpdate() throws {
        let storage = try Storage(self)
        let root = graph.surface(compositor: storage.compositor, stableObjectId: 31)
        let child = graph.surface(compositor: storage.compositor, stableObjectId: 32)
        try #require(child.claimSubsurfaceRole())
        child.attachAsSubsurface(to: root)
        try #require(ftruncate(storage.fd, 2) == 0)
        child.attach(buffer: storage.reference, x: 0, y: 0)
        child.commit()
        try storage.drain()
        let rejected = root.commit()
        #expect(root.currentCommitID != rejected)
        #expect(root.contentQueue.isEmpty)
        #expect(!child.hasCurrentBuffer)
    }

    private func makeDriver(_ spy: RenderServiceSpy) -> RouterRenderDriver {
        let server = graph.server
        server.renderService = spy
        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        for id: UInt64 in [1, 2] {
            server.applyDisplay(OutputState(id: id, name: "Test", mode: mode), primary: id == 1)
        }
        return RouterRenderDriver(server: server, frameCopies: FrameCopyScheduler(server: server))
    }

    private func request(_ storage: Storage) -> OutputCaptureRequest {
        OutputCaptureRequest(
            outputID: 1, width: 1, height: 2, buffer: storage.reference,
            paintsCursor: false, waitsForChange: false)
    }

    @Test(arguments: [false, true])
    func outputWriteJoinsPresentationAndLeavesOtherOutputsFree(writeFirst: Bool) throws {
        let storage = try Storage(self)
        let spy = RenderServiceSpy()
        let driver = makeDriver(spy)
        let copies = driver.frameCopies
        var results: [OutputCaptureResult?] = []
        let id = driver.captureOutput(request(storage)) { results.append($0) }
        try #require(id != nil)
        copies.noteTaken(
            RenderTakenCopies(ids: [spy.frameCopies[0].id], frame: 3, damage: nil),
            submission: .init(outputID: 1, outputGeneration: 1, serial: 7), directScanout: false)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var source: Readback? = Readback(gate: gate)
        weak var retained: Readback?
        retained = source
        spy.frameCopies[0].completion(.copied(source))
        source = nil
        #expect(storage.accounts.used[.operations] == 1)
        #expect(storage.accounts.used[.snapshots] == 16)
        #expect(retained != nil)
        var independent = false
        copies.copy(RenderFrameCopy(outputID: 2, width: 1, height: 2, destination: .pixels)) {
            independent = $0 != nil
        }
        copies.noteTaken(
            RenderTakenCopies(ids: [spy.frameCopies[1].id], frame: 1, damage: nil),
            submission: nil, directScanout: false)
        spy.frameCopies[1].completion(.copied(nil))
        #expect(independent)
        if writeFirst {
            gate.signal()
            try storage.drain()
            #expect(results.isEmpty)
        }
        copies.notePresented(
            .init(outputID: 1, outputGeneration: 1, serial: 7), presentationNs: 123, sequence: 9)
        if !writeFirst {
            #expect(results.isEmpty)
            gate.signal()
            try storage.drain()
        }
        #expect(results.count == 1)
        #expect(results.first??.presentationNs == 123)
        #expect(storage.accounts.used[.snapshots] == 0)
        let bytes = try storage.bytes()
        #expect(bytes == [1, 2, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 5, 6, 7, 8, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test(arguments: [
        "remove", "cancel", "seal", "disconnect", "disconnectAfterWrite", "discard", "unchanged",
    ])
    func captureRetiresOnceAcrossTerminalEvents(action: String) throws {
        let storage = try Storage(self)
        let spy = RenderServiceSpy()
        let driver = makeDriver(spy)
        let copies = driver.frameCopies
        var results: [OutputCaptureResult?] = []
        let id = try #require(driver.captureOutput(request(storage)) { results.append($0) })
        if action == "seal" {
            try #require(fcntl(storage.fd, F_ADD_SEALS, F_SEAL_WRITE) == 0)
        }
        if action == "unchanged" {
            copies.notePresented(
                .init(outputID: 1, outputGeneration: 1, serial: 1),
                presentationNs: 123, sequence: 9)
        }
        copies.noteTaken(
            RenderTakenCopies(ids: [spy.frameCopies[0].id], frame: 3, damage: nil),
            submission: action == "unchanged"
                ? nil : .init(outputID: 1, outputGeneration: 1, serial: 7), directScanout: false)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        spy.frameCopies[0].completion(.copied(Readback(gate: gate)))
        switch action {
        case "remove": copies.outputRemoved(1)
        case "cancel": driver.cancelOutputCapture(id)
        case "disconnect": storage.workers.cancelAll(storage.accounts)
        case "disconnectAfterWrite":
            gate.signal()
            try storage.drain()
            #expect(results.isEmpty)
            storage.workers.cancelAll(storage.accounts)
        case "discard": copies.noteDiscarded(.init(outputID: 1, outputGeneration: 1, serial: 7))
        default:
            copies.notePresented(
                .init(outputID: 1, outputGeneration: 1, serial: 7),
                presentationNs: 456, sequence: 10)
        }
        #expect(results.isEmpty)
        gate.signal()
        try storage.drain()
        if action == "disconnectAfterWrite" {
            copies.notePresented(
                .init(outputID: 1, outputGeneration: 1, serial: 7),
                presentationNs: 456, sequence: 10)
        }
        #expect(results.count == (action == "cancel" ? 0 : 1))
        if action == "unchanged" {
            #expect(results.first??.presentationNs == 123)
        } else if action == "discard" {
            #expect(results.first??.mark.frame == 3)
        } else {
            #expect(results.compactMap { $0 }.isEmpty)
        }
        #expect(storage.accounts.used[.snapshots] == 0)
    }

    private static let windowLayers = WindowCaptureLayers(
        contextID: 1, rootLayerID: 1, outputID: 1, x: 0, y: 0, width: 1, height: 2, scale: 1)

    @Test func windowCopyUsesRequestTimeAndWaitsForStorage() throws {
        let storage = try Storage(self)
        let spy = RenderServiceSpy()
        let driver = makeDriver(spy)
        let publisher = TestScenePublisher()
        graph.server.scenePublisher = publisher
        var answers: [UInt64?] = []
        let start = LinuxMonotonicClock.nowNanoseconds()
        let id = driver.captureWindow(Self.windowLayers, into: storage.reference) {
            answers.append($0)
        }
        let end = LinuxMonotonicClock.nowNanoseconds()
        try #require(id != nil)
        #expect(spy.layerCopies[0].publication.scene.revision == publisher.store.revision)
        spy.layerCopies[0].completion(.copied(Readback()))
        #expect(answers.isEmpty)
        try storage.drain()
        try #require(answers.count == 1)
        let timestamp = try #require(answers[0])
        #expect((start...end).contains(timestamp))
        #expect(try storage.bytes()[12] == 5)
    }

    /// A window copy is drawn from the scene as it is now. When none can be
    /// published the request is refused and the renderer is never asked.
    @Test func windowCopyWithoutASceneIsRefused() throws {
        let storage = try Storage(self)
        let spy = RenderServiceSpy()
        let driver = makeDriver(spy)
        let publisher = TestScenePublisher()
        publisher.hasRoom = false
        graph.server.scenePublisher = publisher
        var answers = 0
        let id = driver.captureWindow(Self.windowLayers, into: storage.reference) { _ in
            answers += 1
        }
        #expect(id == nil)
        #expect(spy.layerCopies.isEmpty)
        #expect(answers == 0)
        #expect(storage.accounts.used[.snapshots] == 0)
    }
}
