import CoreGraphics
import Foundation
import Testing

/// Each renderer draws the same scene of an application that fills the Mac's
/// display. Both take every step. The processes reported here say what the
/// whole application cost the CPU, and which of them a system trace taken
/// meanwhile has to look at for what they cost the GPU.
@MainActor
@Suite(.serialized)
struct RendererComparisonTests {
    /// What changes in a frame, as the fixture names it.
    enum Part: String { case card, all, shadows, glass, signs, beneath, labels, charts, table }

    /// Each renderer goes first once and last once, so that whatever drifts
    /// meanwhile favors neither.
    private static let order = ["graphite", "native", "native", "graphite"]

    // Each is a test of its own, so that a filter can trace one.
    @Test func aCardMoves() async throws { try await compare(.card) }
    @Test func everythingMoves() async throws { try await compare(.all) }
    @Test func shadowsResize() async throws { try await compare(.shadows) }
    @Test func glassMoves() async throws { try await compare(.glass) }
    @Test func textChangesOverGlass() async throws { try await compare(.signs) }
    @Test func aCardMovesBeneathGlass() async throws { try await compare(.beneath) }
    @Test func labelsChange() async throws { try await compare(.labels) }
    @Test func chartsChange() async throws { try await compare(.charts) }
    @Test func aTableChanges() async throws { try await compare(.table) }

    private func compare(_ part: Part) async throws {
        // A display that sleeps asks for no frames.
        let awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Showing a scene")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        for renderer in Self.order {
            let app = try SceneApplication(part: part.rawValue, renderer: renderer)
            defer { app.stop() }
            let halt = try await app.event("rests")
            #expect(app.log.contains("native renderer") == (renderer == "native"))
            #expect(
                Self.fillsTheDisplay(app.processID),
                "\(renderer) shows \(part) in less than the display")
            app.resume()
            let moves = try await app.event("moves")
            let rests = try await app.event("rests", after: halt.step)
            let spent = rests.usage - moves.usage
            let steps = rests.step - moves.step
            print(
                "Scene \(part) renderer=\(renderer) pid=\(app.processID) "
                    + "start=\(moves.time) end=\(rests.time) steps=\(steps) "
                    + "render_us=\(spent.rendererNanoseconds / 1000 / UInt64(steps)) "
                    + "cpu_us=\(spent.nanoseconds / 1000 / UInt64(steps)) "
                    + "kinstructions=\(spent.instructions / 1000 / UInt64(steps)) "
                    + "kcycles=\(spent.cycles / 1000 / UInt64(steps))")
            // The next one fills the display again.
            app.stop()
            try await app.awaitEnd()
        }
    }

    /// Whether a window of `process` covers the main display. Someone who
    /// brings another application forward meanwhile makes this fail.
    private static func fillsTheDisplay(_ process: Int32) -> Bool {
        let display = CGDisplayBounds(CGMainDisplayID())
        let windows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == process,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            return frame.contains(display)
        }
    }
}
