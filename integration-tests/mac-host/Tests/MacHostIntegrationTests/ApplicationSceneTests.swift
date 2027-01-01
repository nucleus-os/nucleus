import AppKit
import CoreGraphics
import Foundation
import Testing

/// An application that fills the Mac's display changes a part of its scene at
/// every step and takes them all. What each prints here says what the whole
/// application cost the CPU, and which process a system trace taken meanwhile
/// has to look at for what it cost the GPU.
@MainActor
@Suite(.serialized)
struct ApplicationSceneTests {
    /// What changes in a frame, as the fixture names it.
    enum Part: String { case card, all, shadows, glass, signs, beneath, labels, charts, table }

    // Each is a test of its own, so that a filter can trace one.
    @Test func aCardMoves() async throws { try await show(.card) }
    @Test func everythingMoves() async throws { try await show(.all) }
    @Test func shadowsResize() async throws { try await show(.shadows) }
    @Test func glassMoves() async throws { try await show(.glass) }
    @Test func textChangesOverGlass() async throws { try await show(.signs) }
    @Test func aCardMovesBeneathGlass() async throws { try await show(.beneath) }
    @Test func labelsChange() async throws { try await show(.labels) }
    @Test func chartsChange() async throws { try await show(.charts) }
    @Test func aTableChanges() async throws { try await show(.table) }

    @Test func windowFrameTiming() async throws { try await show(.card, timing: true) }

    @Test func mutationToPresentation() async throws {
        try await measure([
            "mutation-small", "mutation-large", "mutation-rows", "mutation-plain",
            "mutation-motion",
        ])
    }

    @Test func scrollAfterIdle() async throws {
        try await measure(["mutation-scroll"])
    }

    @Test func scrollAfterFullscreenExit() async throws {
        try await measure(["mutation-scroll"], presentation: .returned)
    }

    @Test func scrollWindowed() async throws {
        try await measure(["mutation-scroll"], presentation: .windowed)
    }

    @Test func immersivePresentation() async throws {
        for name in ["immersive-close", "immersive"] {
            let app = try await SceneApplication(part: name)
            defer { app.stop() }
            let result = try await app.measurement("transition end")
            print(app.log)
            #expect(result == "transition end ok=true")
            if name == "immersive" { #expect(!app.frontmost) }
            app.stop()
            try await app.awaitEnd()
        }
    }

    @Test func denseResize() async throws {
        try await transition("dense-resize")
    }

    @Test func resizeCost() async throws {
        try await transition("resize-cost")
    }

    @Test func liveResize() async throws {
        try await transition("live-resize")
    }

    @Test func interruptedTransitions() async throws {
        try await transition("reverse")
        try await transition("close-entering")
    }

    private func transition(_ name: String) async throws {
        let app = try await SceneApplication(part: name)
        defer { app.stop() }
        if name == "reverse", try await app.measurement("transition ") == "transition hidden" {
            try await app.reopen()
        }
        let result = try await app.measurement("transition end")
        print(app.log)
        let events = app.events
        for (start, end) in zip(events, events.dropFirst())
        where start.name == end.name && start.step == 0 && end.step == 1 {
            let spent = end.usage - start.usage
            print(
                "usage \(start.name) render_ns=\(spent.rendererNanoseconds) cpu_ns=\(spent.nanoseconds)"
                    + " instructions=\(spent.instructions) cycles=\(spent.cycles)"
                    + " pcycles=\(spent.performanceCycles) energy_nj=\(spent.energyNJ)"
                    + " footprint=\(spent.footprint) peak=\(spent.peakFootprint)")
        }
        #expect(result == "transition end ok=true")
        app.stop()
        try await app.awaitEnd()
    }

    @Test func windowTransitions() async throws {
        for name in ["transition-control", "transition"] {
            let app = try await SceneApplication(part: name)
            defer { app.stop() }
            let result = try await app.measurement("transition end")
            for line in app.log.split(separator: "\n") where line.hasPrefix("summary ") {
                print(line)
            }
            print(result)
            #expect(result == "transition end ok=true")
            #expect(app.frontmost)
            app.stop()
            try await app.awaitEnd()
        }
    }

    @Test func editAfterIdle() async throws {
        try await measure(["mutation-single"])
    }

    @Test func metalResume() async throws {
        try await clearAfterIdle(.fullscreen)
    }

    @Test func metalWindowed() async throws {
        try await clearAfterIdle(.windowed)
    }

    @Test func metalWindowedDelay() async throws {
        try await clearAfterIdle(.windowed, part: "metal-delay")
    }

    private func clearAfterIdle(
        _ presentation: SceneApplication.Presentation, part: String = "metal-resume"
    ) async throws {
        let app = try await SceneApplication(part: part, presentation: presentation)
        defer { app.stop() }
        let end = try await app.measurement("control end")
        print(app.log)
        #expect(end == "control end complete=true kept=true")
        #expect(app.frontmost)
        #expect(Self.fillsTheDisplay(app.processID) == (presentation == .fullscreen))
        app.stop()
        try await app.awaitEnd()
    }

    private func measure(
        _ variants: [String], presentation: SceneApplication.Presentation = .fullscreen
    ) async throws {
        let awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Showing a list")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        for variant in variants {
            let launch = DispatchTime.now().uptimeNanoseconds
            let app = try await SceneApplication(part: variant, presentation: presentation)
            defer { app.stop() }
            _ = try await app.measurement("list ready")
            for line in app.log.split(separator: "\n") where line.contains("warm-up") {
                print(line)
            }
            print("startup \(variant) launch_ns=\(launch)", try await app.measurement("list first"))
            let scrolling = variant == "mutation-scroll"
            let single = variant == "mutation-single"
            if scrolling || single {
                try await Task.sleep(for: .milliseconds(500))
                let before = try #require(SceneApplication.Usage(of: app.processID))
                try await Task.sleep(for: .milliseconds(1500))
                let idle = try #require(SceneApplication.Usage(of: app.processID)) - before
                print(
                    "idle \(variant) mode=\(presentation) cpu_ns=\(idle.nanoseconds)",
                    "render_ns=\(idle.rendererNanoseconds) energy_nj=\(idle.energyNJ)",
                    "interrupt_wakes=\(idle.interruptWakes) package_wakes=\(idle.packageWakes)")
            }
            try #require(Self.fillsTheDisplay(app.processID) == (presentation == .fullscreen))
            try #require(app.frontmost)
            app.resume()
            let start = try await app.event("moves", after: -1)
            let end = try await app.event("rests")
            let spent = end.usage - start.usage
            let expected = single ? 1 : (scrolling ? 720 : 360)
            try #require(end.step - start.step == expected && spent.nanoseconds > 0)
            print(
                "usage \(variant) launch=workspace pid=\(app.processID) steps=\(end.step - start.step)"
                    + " start=\(start.time) end=\(end.time) render_ns=\(spent.rendererNanoseconds)"
                    + " cpu_ns=\(spent.nanoseconds) instructions=\(spent.instructions)"
                    + " cycles=\(spent.cycles) pcycles=\(spent.performanceCycles)"
                    + " pinstructions=\(spent.performanceInstructions) energy_nj=\(spent.energyNJ)"
                    + " qos=\(spent.qos.map(String.init).joined(separator: "/"))")
            let result = try await app.measurement("mutation ")
            for line in app.log.split(separator: "\n")
            where line.hasPrefix("edit ") || line.hasPrefix("observation ") {
                print(line)
            }
            print(result)
            #expect(result.hasSuffix("valid=true"))
            // The display keeps a frame that has no time, so one edit takes one.
            if single { #expect(result.contains(" submissions=1 ")) }
            #expect(app.frontmost)
            #expect(Self.fillsTheDisplay(app.processID) == (presentation == .fullscreen))
            app.stop()
            try await app.awaitEnd()
        }
    }

    private func show(_ part: Part, timing: Bool = false) async throws {
        // A display that sleeps asks for no frames.
        let awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Showing a scene")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let app = try await SceneApplication(part: part.rawValue, timing: timing || part == .table)
        defer { app.stop() }
        let halt = try await app.event("rests")
        try #require(app.frontmost)
        #expect(Self.fillsTheDisplay(app.processID), "\(part) shows in less than the display")
        if timing { print(try await app.measurement("effect 1 ")) }
        app.resume()
        let moves = try await app.event("moves")
        let rests = try await app.event("rests", after: halt.step)
        if timing || part == .table {
            let line = try await app.measurement("timing ")
            print(line)
            if timing {
                #expect(line.contains("budget=pass"))
            } else {
                #expect(line.contains("work=250 rebuilt=0 "))
            }
            #expect(line.hasSuffix("steps=250"))
        }
        let spent = rests.usage - moves.usage
        let steps = rests.step - moves.step
        try #require(steps > 0 && spent.nanoseconds > 0)
        #expect(app.frontmost)
        print(
            "Scene \(part) launch=workspace pid=\(app.processID) "
                + "start=\(moves.time) end=\(rests.time) steps=\(steps) "
                + "render_us=\(spent.rendererNanoseconds / 1000 / UInt64(steps)) "
                + "cpu_us=\(spent.nanoseconds / 1000 / UInt64(steps)) "
                + "kinstructions=\(spent.instructions / 1000 / UInt64(steps)) "
                + "kcycles=\(spent.cycles / 1000 / UInt64(steps))")
        // The next one fills the display again.
        app.stop()
        try await app.awaitEnd()
    }

    /// Fullscreen windows stop below the camera housing. Core Graphics reports
    /// their top edge in whole points even when AppKit's inset is fractional.
    private static func fillsTheDisplay(_ process: Int32) -> Bool {
        let display = CGDisplayBounds(CGMainDisplayID())
        let inset = NSScreen.screens.first?.safeAreaInsets.top ?? 0
        let content = display.divided(atDistance: inset.rounded(.up), from: .minYEdge).remainder
        let windows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == process,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            return frame.contains(content)
        }
    }
}
