import Foundation
import Glibc
import ControlProtocol
import SessionTestSupport
import Testing
import WaylandTestSupport

/// A locker without lock surfaces: the session's displays go blank.
@MainActor
private final class LockingClient {
    private let peer: WaylandSocketPeer

    /// Lock the session, returning once every display covered its content.
    init(_ session: TestSession) throws {
        peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
        var registry = WireBuilder()
        registry.message(object: 1, opcode: 1) { $0.newId(2) }
        registry.message(object: 1, opcode: 0) { $0.newId(3) }
        try #require(peer.send(registry))
        let manager = try #require(
            try DeliveryPressure.throughDelete(3, on: peer)
                .filter { $0.objectId == 2 }.compactMap { $0.registryGlobal() }
                .first { $0.interface == "ext_session_lock_manager_v1" })
        var lock = WireBuilder()
        lock.message(object: 2, opcode: 0) {
            $0.uint(manager.name)
            $0.string(manager.interface)
            $0.uint(1)
            $0.newId(3)
        }
        lock.message(object: 3, opcode: 1) { $0.newId(4) }
        try #require(peer.send(lock))
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            try peer.waitReadable(milliseconds: 1000)
            for event in try peer.readAvailable().messages where event.objectId == 4 {
                guard event.opcode == 0 else {
                    throw TestSessionFailure("the session refused the lock")
                }
                return
            }
        }
        throw TestSessionFailure("the session did not confirm the lock")
    }

    func unlock() throws {
        var unlock = WireBuilder()
        unlock.message(object: 4, opcode: 2) { _ in }
        unlock.message(object: 1, opcode: 0) { $0.newId(5) }
        try #require(peer.send(unlock))
        _ = try DeliveryPressure.throughDelete(5, on: peer)
    }
}

extension SessionTests {
    /// Every way work ends early, at once and again and again: clients that
    /// leave with images on screen or never read, a display that goes, a
    /// lock whose client dies, and a compositor told to stop.
    @MainActor
    @Suite
    struct CombinedLifecycleTests {
        private static let steadyColor: UInt32 = 0xff20_5080
        private static let leavingColor: UInt32 = 0xff80_3020

        @Test(.kmsTier)
        func repeatedCyclesUnderLoadReturnWhatTheyTook() async throws {
            try await TestSession.run(connectors: 2) { session in
                let steady = try DeliveryClient(
                    session, width: 480, height: 300, verifyPixels: false, fill: Self.steadyColor)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                let names = try session.outputs().map(\.name).sorted()
                let leaving = try #require(
                    try session.outputs().first { $0.id != output }
                        .flatMap { session.connectorNames.firstIndex(of: $0.name) })
                let pressure = try DeliveryPressure(session)
                let compositor = try #require(session.processID(of: "BitmeadowCompositor"))

                var held: [[String: Int]] = []
                for cycle in 0..<8 {
                    try pressure.begin()
                    var guest: DeliveryClient? = try DeliveryClient(
                        session, width: 320, height: 200, verifyPixels: false,
                        fill: Self.leavingColor, gpu: true)
                    _ = try guest?.present(fill: Self.leavingColor)
                    try await session.unplug(connector: leaving)
                    var locker: LockingClient? = try LockingClient(session)
                    let locked = try session.capture(output, source: .composited)
                    #expect(
                        Self.isBlank(locked),
                        "cycle \(cycle): \(locked.keep(named: "lifecycle-locked"))")
                    // The guest leaves with its image on screen under the
                    // lock, and every other locker dies holding it.
                    withExtendedLifetime(guest) {}
                    guest = nil
                    if cycle.isMultiple(of: 2) {
                        locker = nil
                        locker = try LockingClient(session)
                    }
                    try await session.plug(connector: leaving)
                    try await Self.awaitOutputs(names, in: session)
                    try locker?.unlock()
                    try pressure.finish()

                    // The client that did nothing wrong is served as before.
                    _ = try steady.present(fill: Self.steadyColor)
                    let shown = try session.capture(output, source: .composited)
                    #expect(
                        DeviceLossTests.region(of: Self.steadyColor, in: shown) != nil,
                        "cycle \(cycle): \(shown.keep(named: "lifecycle-unlocked"))")
                    try await session.awaitQuiet(output)
                    held.append(try Self.descriptors(of: compositor))
                }
                let counts = held.map { $0.values.reduce(0, +) }
                print("descriptors after each cycle: \(counts)")
                #expect(session.processID(of: "BitmeadowCompositor") == compositor)
                // The display keeps up to two spare images of a client that
                // stays, as many as its copies happened to overlap. What six
                // cycles leave behind is more than those.
                let changes = held.map { Self.difference(held[1], $0) }
                #expect(
                    changes[7].allSatisfy { $0.value <= ($0.key.hasPrefix("buffer") ? 2 : 0) },
                    "the compositor kept more after each cycle: \(counts), \(changes)")

                // Told to stop amid all of it, the compositor ends every
                // owner itself, and the one that follows starts as locked.
                try pressure.begin()
                let guest = try DeliveryClient(
                    session, width: 320, height: 200, verifyPixels: false,
                    fill: Self.leavingColor, gpu: true)
                let locker = try LockingClient(session)
                try session.signal("BitmeadowCompositor", SIGTERM)
                let deadline = Date().addingTimeInterval(20)
                while !session.log.contains("locked=true"), Date() < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(session.log.contains("shutdown: complete"))
                #expect(session.log.contains("locked=true"), "the session came back unlocked")
                withExtendedLifetime((guest, locker, steady)) {}
            }
        }

        private static func isBlank(_ capture: TestCapture) -> Bool {
            let black = TestColor(red: 0, green: 0, blue: 0)
            return stride(from: 0, to: capture.height, by: 8).allSatisfy { y in
                stride(from: 0, to: capture.width, by: 8).allSatisfy {
                    capture.color(x: $0, y: y) == black
                }
            }
        }

        private static func awaitOutputs(_ names: [String], in session: TestSession) async throws {
            let deadline = Date().addingTimeInterval(10)
            while try session.outputs().map(\.name).sorted() != names {
                try #require(Date() < deadline, "the display did not come back")
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        /// The descriptors the compositor holds, counted by what they are:
        /// every buffer, fence, snapshot and connection has at least one.
        private static func descriptors(of process: pid_t) throws -> [String: Int] {
            let directory = "/proc/\(process)/fd"
            let kinds = try FileManager.default.contentsOfDirectory(atPath: directory).compactMap {
                descriptor -> String? in
                // One closed since the listing has no name.
                guard
                    let name = try? FileManager.default.destinationOfSymbolicLink(
                        atPath: "\(directory)/\(descriptor)")
                else { return nil }
                guard name.hasPrefix("/dmabuf") else { return name.replacing(/[0-9]+/, with: "#") }
                let details = try? String(
                    contentsOfFile: "/proc/\(process)/fdinfo/\(descriptor)", encoding: .utf8)
                let size = details?.firstMatch(of: /size:\s*([0-9]+)/)?.output.1
                return "buffer of \(size ?? "?") bytes"
            }
            return Dictionary(kinds.map { ($0, 1) }, uniquingKeysWith: +)
        }

        /// The kinds `later` holds more or fewer of than `earlier`.
        private static func difference(
            _ earlier: [String: Int], _ later: [String: Int]
        ) -> [String: Int] {
            later.merging(earlier.mapValues(-)) { $0 + $1 }.filter { $0.value != 0 }
        }
    }
}
