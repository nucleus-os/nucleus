import CompositorRenderRuntime
import CompositorServer
import CompositorWindowScene
import Foundation
import Glibc
import Layers
@testable import RenderServerRuntime
import RenderServerTestSupport
import Testing

/// A stand-in for the GPU performance service: a socket the test accepts
/// leases on.
private final class Service {
    let path: String
    let listener: Int32

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nucleus-lease-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true)
        path = directory + "/gpu-performance.sock"
        let descriptor = socket(
            AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_NONBLOCK.rawValue | SOCK_CLOEXEC.rawValue),
            0)
        listener = descriptor
        try #require(descriptor >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { sunPath in
            for (index, byte) in bytes.enumerated() { unsafe sunPath[index] = byte }
        }
        let bound = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
        try #require(listen(descriptor, 4) == 0)
    }

    deinit { close(listener) }

    /// The next lease's connection, or -1 when none is waiting.
    func accept() -> Int32 {
        Glibc.accept(listener, nil, nil)
    }

    /// Everything readable on `connection` now, and whether it ended.
    func read(_ connection: Int32) -> (text: String, ended: Bool) {
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = buffer.withUnsafeMutableBytes {
            unsafe recv(connection, $0.baseAddress, $0.count, Int32(MSG_DONTWAIT))
        }
        return (count > 0 ? String(decoding: buffer[..<count], as: UTF8.self) : "", count == 0)
    }

    func answer(_ connection: Int32, granted: Bool) {
        var reply: [UInt8] = [granted ? UInt8(ascii: "1") : UInt8(ascii: "0"), 10]
        _ = reply.withUnsafeMutableBytes { unsafe send(connection, $0.baseAddress, $0.count, 0) }
    }
}

@Suite struct GPUPerformanceLeaseTests {
    private static let second: UInt64 = 1_000_000_000

    @MainActor
    @Test func openingRequestsPerformanceBeforeAnySubmission() throws {
        let service = try Service()
        let lease = GPUPerformanceLease(renderNode: "renderD128", socketPath: service.path)
        let fixture = try #require(
            WaylandRouterTestFixture(outputs: [.init(id: 1, pixelWidth: 800, pixelHeight: 600)]))
        let desktop = fixture.desktop
        desktop.frameDemand.onAnimationDemand = {
            lease.noteMotionDemand(nowNs: Self.second)
        }
        let author = desktop.sceneAuthor
        let frame = GeometryRect(x: 10, y: 20, width: 400, height: 300)
        try author.surfaceAttached(surfaceID: 1, frame: frame)
        try author.applyLayout(surfaceID: 1, frame: frame, backingFrame: nil)
        desktop.armFrames()
        #expect(service.accept() < 0)

        try author.opened(surfaceID: 1, spring: WindowSpring(mass: 1, stiffness: 200, damping: 20))
        let connection = service.accept()
        try #require(connection >= 0)
        defer { close(connection) }
        #expect(service.read(connection).text == "renderD128\n")
        #expect(lease.releaseDeadlineNs == Self.second + GPUPerformanceLease.holdNs)
    }

    @Test func inputHoldsTheLeaseUntilItHasBeenQuietForTheHoldTime() throws {
        let service = try Service()
        let lease = GPUPerformanceLease(
            renderNode: "renderD128", socketPath: service.path, holdNs: 5 * Self.second)
        #expect(!lease.isHeld)

        lease.noteMotionDemand(nowNs: 10 * Self.second)
        let connection = service.accept()
        try #require(connection >= 0)
        defer { close(connection) }
        #expect(service.read(connection).text == "renderD128\n")
        service.answer(connection, granted: true)
        #expect(lease.releaseDeadlineNs == 15 * Self.second)

        // More input keeps the same lease and moves its end.
        lease.update(nowNs: 12 * Self.second)
        lease.noteMotionDemand(nowNs: 13 * Self.second)
        #expect(service.accept() < 0)
        lease.update(nowNs: 17 * Self.second)
        #expect(lease.isHeld)
        #expect(!service.read(connection).ended)

        lease.update(nowNs: 18 * Self.second)
        #expect(!lease.isHeld)
        #expect(service.read(connection).ended)

        // The next input after quiet takes a new lease.
        lease.noteMotionDemand(nowNs: 30 * Self.second)
        let renewed = service.accept()
        #expect(renewed >= 0)
        close(renewed)
    }

    /// Frames at every refresh hold the lease; a redraw now and then, such
    /// as a blinking cursor, takes none.
    @Test func sustainedCompositionHoldsTheLeaseAndOccasionalFramesDoNot() throws {
        let service = try Service()
        let lease = GPUPerformanceLease(
            renderNode: "renderD128", socketPath: service.path, holdNs: 5 * Self.second)
        let refresh: UInt64 = 8_333_333

        // Two frames a second.
        for frame in 0..<8 as Range<UInt64> {
            lease.noteComposition(nowNs: Self.second + frame * Self.second / 2, refreshNs: refresh)
        }
        #expect(!lease.isHeld)
        #expect(service.accept() < 0)

        // A frame at every refresh: sustained from the fourth.
        let start = 10 * Self.second
        for frame in 0..<3 as Range<UInt64> {
            lease.noteComposition(nowNs: start + frame * refresh, refreshNs: refresh)
        }
        #expect(!lease.isHeld)
        lease.noteComposition(nowNs: start + 3 * refresh, refreshNs: refresh)
        let connection = service.accept()
        try #require(connection >= 0)
        defer { close(connection) }
        service.answer(connection, granted: true)
        #expect(lease.releaseDeadlineNs == start + 3 * refresh + 5 * Self.second)

        // It lapses the hold time after the frames stop.
        lease.update(nowNs: start + 3 * refresh + 5 * Self.second)
        #expect(!lease.isHeld)
    }

    enum Feedback: CaseIterable {
        case continued, idle, cpu, unknown, short, ready, oneMiss, direct, cursor, replaced
    }

    @MainActor
    @Test(arguments: Feedback.allCases)
    func slowFeedbackNeedsTwoGpuMissesAndMoreComposition(_ scenario: Feedback) throws {
        let service = try Service()
        let lease = GPUPerformanceLease(renderNode: "renderD128", socketPath: service.path)
        let fixture = try #require(
            WaylandRouterTestFixture(
                outputs: [.init(id: 1, pixelWidth: 800, pixelHeight: 600)], startNs: Self.second))
        let desktop = fixture.desktop
        let display = try #require(desktop.server.layout.display(id: 1))
        let refresh: UInt64 = 8_333_333
        display.clock = PresentationClock(refreshNs: refresh)
        desktop.onComposition = { period, repeated in
            lease.noteComposition(
                nowNs: fixture.backend.nowNs, refreshNs: period, repeatedOverrun: repeated)
        }
        defer { desktop.onComposition = nil }
        var phase = Self.second
        _ = display.clock.submitted(nowNs: phase, compiledPipelines: 0)
        display.clock.presented(atNs: phase, readyNs: nil, nowNs: phase)
        for id: UInt64 in 1...3 {
            #expect(!lease.isHeld)
            let last = id == 3
            if last && scenario == .cursor {
                desktop.outputCursorSubmitted(outputID: 1)
                display.clock.cursorCommitted()
                desktop.outputCursorPresented(outputID: 1, presentationNs: phase + 1, sequence: id)
                #expect(!lease.isHeld)
            }
            let request = phase + (last && scenario == .idle ? Self.second : 100_000)
            display.clock.request(.surfaceDamage, nowNs: request)
            let tick = try #require(display.clock.nextTickNs)
            let started = display.clock.tick(nowNs: tick)
            let target = try #require(started)
            fixture.backend.advance(toNanoseconds: scenario == .cpu ? target : tick)
            let direct = last && scenario == .direct
            desktop.outputSubmitted(
                OutputSubmission(
                    outputID: 1, outputGeneration: last && scenario == .replaced ? 2 : 1,
                    submissionID: id,
                    contributions: direct
                        ? [.direct(clientSurfaceID: 7, width: 800, height: 600)] : [],
                    compiledPipelines: 0))
            if last { break }
            phase += 3 * refresh
            fixture.backend.advance(toNanoseconds: phase)
            let onTime = scenario == .ready || (scenario == .oneMiss && id == 1)
            var frame = OutputPresentation(
                outputID: 1, outputGeneration: 1, submissionID: id,
                presentationNs: phase, sequence: id, variableRefresh: false, hardwareFlip: true,
                readyNs: onTime ? target : phase - 100_000)
            if scenario != .unknown {
                frame.unblockedGpuNs = scenario == .short ? refresh / 2 : 2 * refresh
            }
            desktop.outputPresented(frame)
        }
        #expect(lease.isHeld == (scenario == .continued))
    }

    @Test func aRefusedLeaseIsNotAskedForAgain() throws {
        let service = try Service()
        let lease = GPUPerformanceLease(
            renderNode: "renderD128", socketPath: service.path, holdNs: 5 * Self.second)
        lease.noteMotionDemand(nowNs: Self.second)
        let connection = service.accept()
        try #require(connection >= 0)
        service.answer(connection, granted: false)
        close(connection)
        lease.update(nowNs: 2 * Self.second)
        #expect(!lease.isHeld)

        lease.noteMotionDemand(nowNs: 3 * Self.second)
        #expect(service.accept() < 0)
        #expect(!lease.isHeld)
    }

    @Test func aMachineWithoutTheServiceIsLeftAlone() {
        let lease = GPUPerformanceLease(
            renderNode: "renderD128",
            socketPath: FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-no-service-\(UUID().uuidString).sock").path)
        lease.noteMotionDemand(nowNs: Self.second)
        #expect(!lease.isHeld)
        #expect(lease.releaseDeadlineNs == nil)
    }
}
