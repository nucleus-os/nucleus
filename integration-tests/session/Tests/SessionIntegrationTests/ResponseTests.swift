import Foundation
import BitmeadowConfig
import ControlProtocol
import SessionTestSupport
import Testing

extension SessionTests {
    /// What the user asks for appears. A virtual display shows that it does,
    /// and the machine's own display measures how soon.
    @MainActor
    @Suite
    struct ResponseTests {
        /// One click is outstanding at a time, and each shows the fixture's
        /// next color: two muted ones of nearly equal brightness, so nothing
        /// flashes on the machine's own display.
        @Test(arguments: [false, true])
        func nativeFrameResponse(installedShell: Bool) async throws {
            let products = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent()
            let shell =
                installedShell ? nil : products.appendingPathComponent("SessionFixture").path
            let config = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: config, shell: shell) { session in
                let app = try session.launch(
                    products.appendingPathComponent("LinuxHostFixtureApp").path,
                    arguments: ["--frame-response"]
                        + (TestSession.measures ? ["--frame-timing"] : []))
                let window = try await session.awaitWindow {
                    $0.processId == app.processID && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                let x = Int(window.frame.x + window.frame.width / 2)
                let y = Int(window.frame.y + window.frame.height / 2)
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(dx: Int32(x), dy: Int32(y))
                try await session.awaitQuiet(output)
                TestSession.report("Response target \(window.frame) at \(x),\(y)")
                for sequence in 1...(TestSession.measures ? 23 : 6) {
                    // Hold the displayed attachment without replacing it. The previous
                    // frame has already presented, so this cannot delay its response.
                    if sequence == 5 { try await Task.sleep(for: .milliseconds(500)) }
                    let injected = DispatchTime.now().uptimeNanoseconds
                    session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                    let prefix = "response \(sequence) "
                    let deadline = ContinuousClock.now + .seconds(5)
                    while !app.log.contains(prefix), ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    let line = try #require(
                        app.log.split(separator: "\n").first { $0.hasPrefix(prefix) })
                    let times = line.split(separator: " ").compactMap { UInt64($0) }
                    try #require(times.count == 3 && times[1] >= injected && times[2] >= times[1])
                    if sequence == 2 { #expect(times[2] - times[1] >= 500_000_000) }
                    try await session.awaitQuiet(output, quiet: 0.1)
                    let shown = try #require(
                        try session.frames().first { $0.output == output }?.latest)
                    try #require(shown.presentationNanoseconds >= times[2])
                    if TestSession.measures {
                        let effect = "effect \(sequence) "
                        let record = try #require(
                            app.log.split(separator: "\n").first { $0.hasPrefix(effect) },
                            "\(app.report)")
                        if try SeatTests.completionOnly(session, output) {
                            let fields = SeatTests.fields(of: String(record))
                            #expect(fields["source"] == "receipt" && fields["latency_ns"] == nil)
                            let elapsed = try #require(fields["receipt_ns"].flatMap { UInt64($0) })
                            let start = try #require(fields["occurred"].flatMap { UInt64($0) })
                            #expect(start + elapsed >= times[2])
                            #expect(start + elapsed <= shown.presentationNanoseconds)
                        }
                        TestSession.report(String(record))
                    }
                    let image = try session.capture(output, source: .composited)
                    try #require(x >= 0 && y >= 0 && x < image.width && y < image.height)
                    let color = image.color(x: x, y: y)
                    let expected =
                        sequence.isMultiple(of: 2)
                        ? TestColor(red: 51, green: 54, blue: 61)
                        : TestColor(red: 61, green: 54, blue: 51)
                    try #require(color.isNear(expected, tolerance: 1), "\(color)")
                    TestSession.report(
                        "Native response shell=\(installedShell) seq=\(sequence) input=\(injected) handler=\(times[1]) handlerEnd=\(times[2]) latest=\(shown.presentationNanoseconds) pixel=\(color)"
                    )
                }
            }
        }

        /// The overlay maps a new surface: the shell asks for it, the
        /// compositor configures it, the shell draws its first frame, and the
        /// compositor's next frame shows it, three refreshes at 60 Hz. 100 ms
        /// is the bound under which a response reads as instantaneous.
        @Test func theHotkeyOverlayAnswersAtOnce() async throws {
            try await TestSession.run { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                try await session.awaitQuiet(output, quiet: 1)
                // A panel or wallpaper update may present before the
                // overlay. Follow the first frame with visible lettering
                // over the plain background, below the panel.
                func showsOverlay(_ frame: TestRecordedFrame) -> Bool {
                    let image = frame.capture
                    var changed = 0
                    for y in (image.height / 10)..<(image.height / 3) {
                        let background = image.color(x: 0, y: y)
                        for x in (image.width / 4)..<(image.width * 3 / 4)
                        where !image.color(x: x, y: y).isNear(background, tolerance: 40) {
                            changed += 1
                            if changed >= 32 { return true }
                        }
                    }
                    return false
                }
                let recorder = TestRecorder(session.client, output: output, width: 480)
                try await recorder.awaitRecording()
                try await recorder.awaitFrame { !showsOverlay($0) }
                let asked = monotonicNS()
                try session.perform(.toggleHotkeyOverlay)
                var opened: TestRecordedFrame?
                try await recorder.awaitFrame { frame in
                    guard showsOverlay(frame) else { return false }
                    opened = frame
                    return true
                }
                let shown = try #require(opened)
                if TestSession.measures {
                    let presented = try #require(shown.presentation?.presentationNanoseconds)
                    try #require(presented >= asked)
                    let answered = Double(presented - asked) / 1e6
                    TestSession.report("Hotkey overlay answered_ms=\(answered)")
                    #expect(answered <= 100, "the hotkey overlay took \(answered) ms to show")
                }
                // It has the keyboard, and Escape closes it.
                session.keyboard.strike(1)
                try await recorder.awaitFrame {
                    $0.frame > shown.frame && !showsOverlay($0)
                }
                _ = try recorder.stop()
            }
        }
    }
}
