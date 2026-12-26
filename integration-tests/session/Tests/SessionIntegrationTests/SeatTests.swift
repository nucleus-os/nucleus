import Foundation
import Glibc
import ControlProtocol
import NucleusPresentation
import CompositorDrmC
import SessionTestSupport
import Testing

extension SessionTests {
    /// What only the machine's own seat shows: a VT switch, the scanout the
    /// display controller was given, direct scanout and variable refresh of a
    /// fullscreen client, and a physical connector's hotplug.
    @MainActor
    @Suite(.seatTier)
    struct SeatTests {
        /// Hold three equal-area markers in a nonperiodic order. A checksum
        /// request itself updates the head, so bracket it after the flip
        /// and reject any intervening compositor presentation.
        @Test func heldMarkersMatchDisplayChecksums() async throws {
            try await markers(.checksums)
        }

        /// Observe idle without a checksum update or an RM counter request.
        @Test func stationaryDisplayWithoutQueries() async throws {
            try await markers(.stationary)
        }

        /// One privileged arm per trace. The driver consumes it on the first
        /// successful checksum, before any subsequent marker is submitted.
        @Test func armedDisplayObservation() async throws {
            let path = "/sys/module/nvidia_modeset/parameters/nucleus_probe"
            guard let request = try? String(contentsOfFile: path, encoding: .utf8),
                let word = UInt64(request.trimmingCharacters(in: .whitespacesAndNewlines)),
                (1...5).contains(word & 255) || (7...8).contains(word & 255)
            else {
                try Test.cancel("no NVIDIA display observation armed")
            }
            try await markers(.armed(Int(word & 255)))
            let remaining = try String(contentsOfFile: path, encoding: .utf8)
            #expect(remaining.trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        }

        @Test func isolatedCursorFeedback() async throws {
            try await markers(.cursor(continuous: false))
        }

        @Test func armedCursorTransitions() async throws {
            let path = "/sys/module/nvidia_modeset/parameters/nucleus_probe"
            guard let request = try? String(contentsOfFile: path, encoding: .utf8),
                let word = UInt64(request.trimmingCharacters(in: .whitespacesAndNewlines)),
                word & 255 == 1
            else { try Test.cancel("no NVIDIA checksum capture armed") }
            try await markers(.cursor(continuous: true))
            let remaining = try String(contentsOfFile: path, encoding: .utf8)
            #expect(remaining.trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        }

        private enum MarkerRun: Equatable {
            case checksums, stationary, cursor(continuous: Bool), armed(Int)
        }

        private func markers(_ run: MarkerRun) async throws {
            // Keep the desktop in the checksum baseline. During a probe a
            // panel update can replace the marker's feedback and change the
            // full-output checksum even when the client holds its buffer.
            let fixture = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("SessionFixture")
            let config: String?
            switch run {
            case .cursor, .armed(7), .armed(8):
                let outputs = Self.connectedConnectors().map {
                    #"{"name":"\#($0)","adaptive_sync":false}"#
                }
                config = """
                    {"input":{"mouse":{"accel_profile":"flat","accel_speed":0}},
                     "outputs":[\(outputs.joined(separator: ","))]}
                    """
            default:
                config = nil
            }
            let shell = run == .checksums ? nil : fixture.path
            try await TestSession.run(configuration: config, shell: shell) { session in
                try await session.awaitMilestone("shellReady")
                let gray: UInt32 = 0xff_34_34_34
                let client = try DeliveryClient(
                    session, width: 480, height: 300, verifyPixels: false, fill: gray)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let id = try #require(window.output)
                @MainActor func frames() throws -> ControlOutputFrames {
                    try #require(try session.frames().first { $0.output == id })
                }
                try await session.awaitQuiet(id)
                let name = try frames().name
                let card = try Self.card(of: name)
                let driver = try FileManager.default.destinationOfSymbolicLink(
                    atPath: "/sys/class/drm/\(card)/device/driver")
                guard driver.hasSuffix("/nvidia") else {
                    try Test.cancel("the display checksum query requires NVIDIA")
                }
                if case .cursor(let continuous) = run {
                    defer { withExtendedLifetime(client) {} }
                    session.pointer.move(dx: -10_000, dy: -10_000)
                    session.pointer.move(dx: 200, dy: 200)
                    try await session.awaitQuiet(id)
                    let baseline = try frames()
                    var checksums: [Int32: UInt32] = [:]
                    if continuous {
                        let origin = try #require(baseline.latest?.cursor)
                        let initial = try #require(try Self.checksum(of: name))
                        checksums[origin.x] = initial
                        TestSession.report("Cursor x=\(origin.x) y=\(origin.y) checksum=\(initial)")
                        // Isolate transitions in both directions before the sweep.
                        for dx: Int32 in [8, 16, -24] {
                            try await Task.sleep(for: .milliseconds(48))
                            session.pointer.move(dx: dx, dy: 0)
                        }
                        try await Task.sleep(for: .milliseconds(48))
                    }
                    // Cross several refresh boundaries without changing the primary.
                    for step in 0..<120 {
                        session.pointer.move(dx: step % 24 < 12 ? 2 : -2, dy: 0)
                        try await Task.sleep(for: .milliseconds(4))
                    }
                    try await session.awaitQuiet(id, quiet: 1.2)
                    let burst = try frames()
                    try #require(burst.presentedFrames > baseline.presentedFrames)
                    // Wait out the one-second DMA capture before any more
                    // checksum queries. Revisit all thirteen sweep positions.
                    let offsets: [Int32] =
                        continuous
                        ? Array(repeating: 2, count: 12) + [-24]
                        : [16, 16, 16, -16, -16, 32]
                    for dx in offsets {
                        let previous = try frames()
                        session.pointer.move(dx: dx, dy: 0)
                        let changed = try await Self.await(seconds: 5) {
                            try frames().latest?.cursor != previous.latest?.cursor
                        }
                        try #require(changed)
                        let held = try frames()
                        let place = try #require(held.latest?.cursor)
                        try #require(held.latest?.composition == nil)
                        let crc = try #require(try Self.checksum(of: name))
                        let after = try frames()
                        try #require(held.presentedFrames == after.presentedFrames)
                        TestSession.report("Cursor x=\(place.x) y=\(place.y) checksum=\(crc)")
                        if let prior = checksums.updateValue(crc, forKey: place.x) {
                            #expect(prior == crc)
                        }
                    }
                    #expect(checksums.count == (continuous ? 13 : 3))
                    #expect(Set(checksums.values).count == checksums.count)
                    return
                }
                var references: [Int: UInt32] = [:]
                func chart(_ marker: Int) -> [[UInt32]] {
                    var pixels = Array(repeating: Array(repeating: gray, count: 9), count: 5)
                    // Even consecutive moves change only two small patches by four levels.
                    pixels[2][1 + marker * 3] = 0xff_38_38_38
                    return pixels
                }
                if run == .stationary {
                    _ = try client.present(chart: chart(0))
                    try await session.awaitQuiet(id)
                    let held = try frames()
                    try #require(held.latest?.presentationNanoseconds == client.lastPresentation)
                    let start = monotonicNS()
                    try await Task.sleep(for: .seconds(10))
                    let end = monotonicNS()
                    let after = try frames()
                    TestSession.report("Stationary output=\(id.rawValue) start=\(start) end=\(end)")
                    #expect(held.presentedFrames == after.presentedFrames)
                    #expect(held.latest == after.latest)
                    return
                }
                if case .armed(let probe) = run {
                    // Prepare devices serially before the one-second capture.
                    let submission = probe == 8
                    let timed = probe == 7
                    let capture = probe == 1 || timed || submission
                    let loads = capture ? (0..<3).map { _ in GPULoad() } : []
                    defer { for load in loads { load.finish() } }
                    _ = try client.present(chart: chart(0))
                    try await session.awaitQuiet(id)
                    let initial = try #require(try Self.checksum(of: name))
                    TestSession.report("Display probe=\(probe) initial=\(initial)")
                    if !capture {
                        // No queries or additional client commits between the
                        // two independent RM reads. Verify idle in the trace.
                        try await Task.sleep(for: .seconds(10))
                        return
                    }
                    references[0] = initial
                    // Isolated transitions bound the checksum index independently.
                    // Keep adjacent images distinct. Sweep the gap after feedback
                    // across a refresh, interleaving consecutive submissions.
                    let sequence = [1, 2, 0, 2, 1, 2, 0]
                    // Probe 7 alternates controls with 18 threshold attempts.
                    // Repeat the eight offsets under load, then approach
                    // and cross expiry. Finish on an untimed reference.
                    let loadStart = timed ? 16 : 18
                    let loadEnd = submission ? 36 : (timed ? 34 : 46)
                    for index in 0..<(probe == 1 ? 49 : 37) {
                        // Submit independent GPU work during the phase sweep.
                        // Only a measured render fence establishes delayed readiness.
                        if index == loadStart { for load in loads { load.start() } }
                        if index == loadEnd {
                            for load in loads {
                                TestSession.report("Marker GPU batches us=\(load.stop())")
                            }
                        }
                        let marker = sequence[index % sequence.count]
                        let gapUs: Int
                        if submission {
                            // Probe 8 delays only the ready atomic request. Keep
                            // the client early on both passes over the nine leads.
                            gapUs = index == 0 || index == 36 ? 38_000 : 0
                        } else if timed {
                            switch index {
                            case 0, 36: gapUs = 38_000
                            case 33: gapUs = 7_000
                            case 35: gapUs = 11_000
                            default: gapUs = index.isMultiple(of: 2) ? 2_000 : 0
                            }
                        } else if index < 3 || index >= 46 {
                            gapUs = 38_000
                        } else if index < 18 || index.isMultiple(of: 2) {
                            gapUs = 0
                        } else {
                            gapUs = 1_000 + (index - 19) * 260
                        }
                        if gapUs > 0 { try await Task.sleep(for: .microseconds(gapUs)) }
                        _ = try client.present(chart: chart(marker))
                        TestSession.report(
                            "Burst marker=\(marker) send=\(client.lastCommitStart) "
                                + "feedback=\(client.lastPresentation) gapUs=\(gapUs)")
                    }
                    // Collect reference checksums only after the bounded DMA
                    // capture. Any overlap invalidates the capture in NVKMS.
                    try await Task.sleep(for: .seconds(1))
                }
                for marker in [0, 1, 2, 0, 2, 1, 2, 1, 0] {
                    _ = try client.present(chart: chart(marker))
                    let feedback = client.lastPresentation
                    try await session.awaitQuiet(id, quiet: 0.15)
                    let held = try frames()
                    try #require(held.latest?.presentationNanoseconds == feedback)
                    let start = monotonicNS()
                    var checksum: UInt32?
                    for _ in 0..<3 {
                        checksum = try Self.checksum(of: name)
                        if checksum != nil { break }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    let end = monotonicNS()
                    let value = try #require(checksum)
                    let after = try frames()
                    TestSession.report(
                        "Held marker=\(marker) output=\(id.rawValue) send=\(client.lastCommitStart) "
                            + "feedback=\(feedback) start=\(start) end=\(end) crc=\(value)")
                    try #require(held.presentedFrames == after.presentedFrames)
                    try #require(held.latest == after.latest)
                    if let reference = references[marker] {
                        #expect(value == reference)
                    } else {
                        references[marker] = value
                    }
                }
                #expect(Set(references.values).count == 3)
            }
        }

        /// Observe the physical display alongside the reported plane state.
        /// A composited capture can only check the chart before conversion.
        @Test func neutralRampAndPrimariesOnThePhysicalOutput() async throws {
            let profile = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-chart-\(getpid()).icc")
            try Data(DisplayProfile.sRGB.bytes).write(to: profile)
            defer { try? FileManager.default.removeItem(at: profile) }
            let outputs = Self.connectedConnectors().map {
                #"{"name": "\#($0)", "color_profile": "\#(profile.path)"}"#
            }
            let fixture = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("SessionFixture")
            try await TestSession.run(
                configuration: #"{"outputs": [\#(outputs.joined(separator: ", "))]}"#,
                shell: fixture.path
            ) { session in
                let client = try DeliveryClient(
                    session, width: 1200, height: 480, verifyPixels: false)
                defer { withExtendedLifetime(client) {} }
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let id = try #require(window.output)
                _ = try client.present(chart: DisplayChart.rows)
                try await session.awaitQuiet(id)
                let output = try #require(try session.outputs().first { $0.id == id })
                let displayed = try #require(output.path?.displayed)
                print("Physical chart \(output.color) \(displayed)")
                #expect(output.colorProfileError == nil)
                #expect(!displayed.direct)
                try await Task.sleep(for: .seconds(7))
            }
        }

        /// Linux evdev key codes.
        private enum Key {
            static let enter: UInt16 = 28
            /// The letters of "nucleus".
            static let word: [UInt16] = [49, 22, 46, 38, 18, 22, 31]
        }

        /// Away, the session presents nothing; back, it presents again, the
        /// key window is still key, and typing reaches it.
        @Test func aVTSwitchAwayAndBackKeepsTheKeyWindow() async throws {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-vt-typed-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            try await TestSession.run { session in
                _ = try Kitty.launch(
                    in: session, title: "seat-vt", command: ["sh", "-c", "cat > \(file.path)"])
                let window = try await session.awaitWindow {
                    $0.title == "seat-vt" && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()

                try await session.switchAway()
                // A frame already in flight may still land.
                try await Task.sleep(for: .milliseconds(500))
                let settled = recorder.events.count
                try await Task.sleep(for: .seconds(2))
                let presentedAway = recorder.events[settled...].filter {
                    $0.kind == .framePresented
                }
                #expect(presentedAway.isEmpty, "presented \(presentedAway.count) frames while away")
                let left = try Self.colorLeftOnTheDisplays()
                #expect(left.isEmpty, "what shows meanwhile inherits \(left)")

                try await session.switchBack()
                _ = try await recorder.awaitEvent(timeoutSeconds: 3) {
                    $0.kind == .framePresented && $0.output == output
                }
                _ = recorder.stop()
                #expect(try session.windows().first { $0.id == window.id }?.focused == true)

                for key in Key.word { session.keyboard.strike(key) }
                session.keyboard.strike(Key.enter)
                let deadline = Date().addingTimeInterval(10)
                var typed = ""
                while Date() < deadline {
                    typed = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                    if typed == "nucleus\n" { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(typed == "nucleus\n", "kitty's shell read \(typed.debugDescription)")
            }
        }

        /// A session that locked, was switched away from and came back is still
        /// locked, and shows none of its windows from its first frame.
        @Test func aLockedSessionStaysLockedAcrossAVTSwitch() async throws {
            try await TestSession.run(configuration: DeviceLossTests.locking) { session in
                let client = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false,
                    fill: DeviceLossTests.idleColor)
                defer { withExtendedLifetime(client) {} }
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                try await session.awaitQuiet(output)
                session.keyboard.strike(42)
                try #require(
                    DeviceLossTests.showsWindows(try session.capture(output, source: .composited)),
                    "the window is not shown")
                try await Task.sleep(for: .seconds(7))
                let locked = try session.capture(output, source: .composited)
                try #require(
                    !DeviceLossTests.showsWindows(locked),
                    "the session did not lock: \(locked.keep(named: "seat-lock"))")

                try await session.switchAway()
                try await Task.sleep(for: .seconds(1))
                try await session.switchBack()
                // The output takes no copy until it is back.
                let returned = Date().addingTimeInterval(5)
                var first: TestCapture?
                while first == nil, Date() < returned {
                    first = try? session.capture(output, source: .composited)
                    try await Task.sleep(for: .milliseconds(5))
                }
                var captures = [try #require(first, "the output did not come back")]
                for _ in 0..<12 {
                    captures.append(try session.capture(output, source: .composited))
                    try await Task.sleep(for: .milliseconds(100))
                }
                for capture in captures {
                    try #require(
                        !DeviceLossTests.showsWindows(capture),
                        "a window shows: \(capture.keep(named: "seat-lock-returned"))")
                }
            }
        }

        /// Each output attaches with a scanout format and a modifier for each
        /// slot, rendered on the display's own GPU with no copy between them.
        /// A login on a VT starts the supervisor through the launcher in a
        /// delegated unit of its own, and the compositor takes the seat
        /// through that login's logind session.
        @Test func aVTLoginRunsTheSessionInADelegatedUnitOnItsLogindSession() async throws {
            try await TestSession.run { session in
                let cgroup = try #require(session.cgroup, "the status file records no cgroup")
                // The launcher's unit, with the session's delegated subtree
                // inside it.
                let path = cgroup.split(separator: "/").map(String.init)
                let unit = path.dropLast().last ?? ""
                #expect(
                    unit.hasPrefix("nucleus-session-") && unit.hasSuffix(".service")
                        && path.contains("session.slice"),
                    "the session runs in \(cgroup), not the launcher's unit")
                // Only a delegated unit holds the session's leaves.
                for role in ["supervisor", "compositor", "shell"] {
                    #expect(
                        !session.processes(inLeaf: role).isEmpty, "no process in the \(role) leaf")
                }
                let login = try #require(session.logindSession)
                let compositor = try #require(session.environment(of: "NucleusCompositor"))
                #expect(
                    compositor["XDG_SESSION_ID"] == login,
                    "the compositor's XDG_SESSION_ID is \(compositor["XDG_SESSION_ID"] ?? "unset"), the login's \(login)"
                )
            }
        }

        @Test func eachOutputAttachesWithAScanoutFormatAndModifiers() async throws {
            try await TestSession.run { session in
                let outputs = try session.outputs().filter(\.enabled)
                try #require(!outputs.isEmpty)
                let attached = session.log.split(separator: "\n").filter {
                    $0.contains("[renderer-drm]") && $0.contains(": attached ")
                }
                #expect(
                    attached.count >= outputs.count,
                    "\(outputs.count) outputs, attach lines: \(attached)")
                for line in attached {
                    let fields = Self.fields(of: String(line))
                    #expect(
                        fields["scanout"].map { !$0.isEmpty } == true, "no scanout format: \(line)")
                    let modifiers = fields["modifiers"] ?? ""
                    #expect(modifiers.hasPrefix("[\"0x"), "no slot modifiers: \(line)")
                    // DRM_FORMAT_MOD_INVALID would mean the driver chose.
                    #expect(
                        !modifiers.contains("0xffffffffffffff"), "an implicit modifier: \(line)")
                    #expect(fields["copied_from"] == nil, "a copy between devices: \(line)")
                    // A link that carries ten bits scans out ten.
                    if let bits = fields["link_bpc"].flatMap({ Int($0) }), bits >= 10 {
                        #expect(
                            fields["scanout"] == "AB30", "a ten-bit link scans out 8-bit: \(line)")
                    }
                }
            }
        }

        /// Whether `output` came to scan a client's buffer out.
        private static func directScanout(_ session: TestSession, _ output: OutputID) async throws
            -> Bool
        {
            try await Self.await(seconds: 5) {
                try session.frames().first { $0.output == output }?.directScanout == true
            }
        }

        /// A fullscreen kitty allocates from its surface's scanout tranche, and
        /// its output scans its buffers out without composing them, when the
        /// output shows sRGB as it is or its primary plane converts; on a
        /// display that needs the final pass, the decision names the
        /// conversion instead.
        /// At 1.75 a 3840×2160 display is 2194.3 points wide: the window is
        /// 2195 points, its buffer a pixel past the mode, which the plane
        /// crops.
        @Test(arguments: [1, 1.75])
        func aFullscreenKittyScansOutDirectly(scale: Double) async throws {
            let configuration =
                #"{"outputs": ["#
                + Self.connectedConnectors().map { #"{"name": "\#($0)", "scale": \#(scale)}"# }
                .joined(separator: ", ") + "]}"
            try await TestSession.run(configuration: configuration) { session in
                let kitty = try Kitty.launch(
                    in: session, title: "seat-scanout", command: Self.busyShell(every: 0.02),
                    options: Self.everyFrame, startAs: "fullscreen", debugRendering: true)
                let window = try await session.awaitWindow {
                    $0.title == "seat-scanout" && $0.fullscreen && !$0.animating
                }
                let output = try #require(window.output)
                let scanning = try await Self.directScanout(session, output)
                let frames = try session.frames().first { $0.output == output }
                let attached = session.log.split(separator: "\n").first {
                    $0.contains("[renderer-drm]") && $0.contains(": attached ")
                }
                // A display that converts sRGB scans kitty out where its
                // primary plane converts; otherwise the decision names the
                // conversion.
                let fields = attached.map { Self.fields(of: String($0)) }
                if fields?["preserves_srgb"] == "false", fields?["plane_conversion"] != "true",
                    !scanning
                {
                    #expect(
                        session.log.contains("output:color conversion"),
                        "no color-conversion block: \(Self.scanoutLines(session.log))")
                    return
                }
                let path = try session.outputs().first { $0.id == output }?.path
                #expect(
                    scanning,
                    "\(output) composed kitty's frames instead of scanning them out at \(scale): \(String(describing: path))\n\(String(describing: frames))\n\(Self.scanoutLines(session.log))\nkitty's graphics libraries: \(Self.graphicsLibraries(of: kitty.processID))\n\(kitty.report)"
                )
            }
            let left = try Self.colorLeftOnTheDisplays()
            #expect(left.isEmpty, "the next desktop inherits \(left)")
        }

        /// A session whose compositor dies twice ends, and what shows next
        /// inherits none of its colors.
        @Test func aSessionWhoseCompositorDiesLeavesNoColor() async throws {
            try await TestSession.run { session in
                let first = try session.signal("NucleusCompositor", SIGKILL)
                let replaced = try await Self.await(seconds: 30) {
                    guard let current = session.processID(of: "NucleusCompositor"),
                        current != first, let frames = try? session.frames()
                    else { return false }
                    return !frames.isEmpty && frames.allSatisfy { $0.presentedFrames > 0 }
                }
                try #require(replaced, "no compositor replaced the first")
                _ = try session.signal("NucleusCompositor", SIGKILL)
                let ended = try await Self.await(seconds: 20) { !session.isRunning }
                #expect(ended, "the supervisor ended the session")
            }
            let left = try Self.colorLeftOnTheDisplays()
            #expect(left.isEmpty, "the next desktop inherits \(left)")
        }

        /// An application that draws two pictures in turn into the buffers it
        /// rotates shows those two alone when its buffers go straight to the
        /// screen. The checksum the display controller takes of what it sends
        /// sees any pixel that differs: a display given memory it cannot read
        /// shows other memory instead. The window renders in the display's own
        /// colors, so nothing has to convert it.
        @Test func aWindowsBuffersReachTheScreenUnchanged() async throws {
            try await TestSession.run { session in
                let application = URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp").path
                let app = try session.launch(application, arguments: ["--two-pictures"])
                let window = try await session.awaitWindow {
                    $0.processId == app.processID && $0.fullscreen && !$0.animating
                }
                let id = try #require(window.output)
                let output = try #require(try session.outputs().first { $0.id == id })
                let scanning = try await Self.directScanout(session, id)
                // The buffers it drew before it was offered the display's
                // layouts and colors retire.
                try await Task.sleep(for: .seconds(1))
                var presented = 0
                var checksums: [UInt32: Int] = [:]
                var after = try #require(try session.frames().first { $0.output == id })
                for _ in 0..<12 {
                    // Taking a checksum stops the display's updates for most
                    // of a second, so the buffers rotate at their own rate
                    // between two, and each is of the buffer held meanwhile.
                    let before = after
                    try await Task.sleep(for: .milliseconds(250))
                    after = try #require(try session.frames().first { $0.output == id })
                    presented += Int(after.presentedFrames - before.presentedFrames)
                    // The driver does not always have one.
                    if let checksum = try Self.checksum(of: output.name) {
                        checksums[checksum, default: 0] += 1
                    }
                    after = try #require(try session.frames().first { $0.output == id })
                }
                TestSession.report(
                    "Two pictures on \(output.name): direct \(after.directScanout), "
                        + "\(presented) frames, checksums \(checksums)")
                #expect(presented > 100, "\(presented) frames in 3 s")
                #expect(checksums.count <= 2, "the display showed \(checksums.count) pictures")
                #expect(
                    scanning && after.directScanout,
                    "\(output.name) composed the window: \(Self.scanoutLines(session.log))")
            }
        }

        /// Match held fullscreen buffers to the link after continuous rotation.
        /// A click moves one muted patch. Only the physical NVIDIA seat has
        /// the checksum query, which can itself pause scanout updates.
        @Test func fixedDirectMarkersMatchDisplayChecksums() async throws {
            let outputs = Self.connectedConnectors().map {
                #"{"name":"\#($0)","adaptive_sync":false}"#
            }
            let config = #"{"outputs":[\#(outputs.joined(separator: ","))]}"#
            try await TestSession.run(configuration: config) { session in
                let application = URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp").path
                let app = try session.launch(
                    application, arguments: ["--two-pictures", "--hold-on-click"])
                let window = try await session.awaitWindow {
                    $0.processId == app.processID && $0.fullscreen && $0.focused && !$0.animating
                }
                let id = try #require(window.output)
                @MainActor func frames() throws -> ControlOutputFrames {
                    try #require(try session.frames().first { $0.output == id })
                }
                let name = try frames().name
                let card = try Self.card(of: name)
                let driver = try FileManager.default.destinationOfSymbolicLink(
                    atPath: "/sys/class/drm/\(card)/device/driver")
                guard driver.hasSuffix("/nvidia") else {
                    try Test.cancel("the display checksum query requires NVIDIA")
                }
                let scanning = try await Self.directScanout(session, id)
                try #require(scanning, "\(Self.scanoutLines(session.log))")
                let before = try frames()
                try await Task.sleep(for: .seconds(2))
                let rotating = try frames()
                try #require(rotating.directScanout && !rotating.variableRefresh)
                try #require(rotating.presentedFrames > before.presentedFrames)
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(
                    dx: Int32(window.frame.width / 2), dy: Int32(window.frame.height / 2))
                var references: [Int: UInt32] = [:]
                for step in 1...9 {
                    let sent = monotonicNS()
                    session.pointer.strike(TestSeatInputDevice.Code.buttonLeft)
                    let prefix = "held \(step) "
                    let handled = try await Self.await(seconds: 5) { app.log.contains(prefix) }
                    try #require(handled)
                    let line = try #require(
                        app.log.split(separator: "\n").first { $0.hasPrefix(prefix) })
                    let start = try #require(UInt64(line.dropFirst(prefix.count)))
                    try await session.awaitQuiet(id, quiet: 0.15)
                    let held = try frames()
                    let shown = try #require(held.latest?.presentationNanoseconds)
                    let plane = try #require(
                        try session.outputs().first { $0.id == id }?.path?.displayed)
                    try #require(held.directScanout && !held.variableRefresh)
                    try #require(plane.direct && !plane.overlayPlane)
                    try #require(start >= sent && shown >= start)
                    let read = monotonicNS()
                    try #require(shown <= read)
                    var checksum: UInt32?
                    for _ in 0..<3 {
                        checksum = try Self.checksum(of: name)
                        if checksum != nil { break }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    let crc = try #require(checksum)
                    let after = try frames()
                    try #require(
                        held.presentedFrames == after.presentedFrames && held.latest == after.latest
                    )
                    let marker = step % 3
                    print(
                        "Direct marker=\(marker) send=\(sent) start=\(start) shown=\(shown) read=\(read) crc=\(crc)"
                    )
                    if let reference = references[marker] {
                        #expect(crc == reference)
                    } else {
                        references[marker] = crc
                    }
                }
                #expect(Set(references.values).count == 3)
            }
        }

        /// A panel over a fullscreen window leaves the window's buffers on
        /// their plane, at the window's own rate, and the display sends no
        /// picture but the window's two under the panel. The panel never
        /// changes, and the two pictures are one step of gray apart. A
        /// composed frame converts the window's colors elsewhere, so its
        /// checksum can differ by rounding alone and proves nothing here.
        @Test func aPanelOverAFullscreenWindowLeavesItOnItsPlane() async throws {
            try await TestSession.run { session in
                let application = URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent().appendingPathComponent("LinuxHostFixtureApp").path
                let app = try session.launch(application, arguments: ["--two-pictures"])
                let window = try await session.awaitWindow {
                    $0.processId == app.processID && $0.fullscreen && !$0.animating
                }
                let id = try #require(window.output)
                let output = try #require(try session.outputs().first { $0.id == id })
                try #require(
                    try await Self.directScanout(session, id),
                    "\(output.name) composed the window: \(Self.scanoutLines(session.log))")
                @MainActor func frames() throws -> ControlOutputFrames {
                    try #require(try session.frames().first { $0.output == id })
                }
                /// The checksums of what the display shows, and how it shows it.
                @MainActor func pictures() async throws -> (
                    direct: Set<Bool>, presented: Int, checksums: [UInt32: Int]
                ) {
                    try await Task.sleep(for: .seconds(1))
                    var direct: Set<Bool> = []
                    var presented = 0
                    var checksums: [UInt32: Int] = [:]
                    for _ in 0..<10 {
                        let before = try frames()
                        try await Task.sleep(for: .milliseconds(250))
                        let after = try frames()
                        direct.insert(after.directScanout)
                        presented += Int(after.presentedFrames - before.presentedFrames)
                        if let checksum = try Self.checksum(of: output.name) {
                            checksums[checksum, default: 0] += 1
                        }
                    }
                    return (direct, presented, checksums)
                }
                let bare = try await pictures()
                let panel = try LayerPanel(session, color: 0xff_20_22_26)
                let covered = try await pictures()
                let path = try #require(try session.outputs().first { $0.id == id }?.path)
                withExtendedLifetime(panel) {}
                #expect(path.displayed?.overlayPlane == true, "\(path)")
                #expect(path.presentedCovered > 100, "\(path)")
                TestSession.report(
                    "A panel on \(output.name): bare \(bare), covered \(covered)")
                #expect(bare.direct == [true])
                #expect(covered.direct == [true], "\(Self.scanoutLines(session.log))")
                #expect(covered.presented > 100, "\(covered.presented) frames in 2.5 s")
                #expect(covered.checksums.count <= 2)
                #expect(Set(covered.checksums.keys).isDisjoint(with: bare.checksums.keys))
            }
            let left = try Self.colorLeftOnTheDisplays()
            #expect(left.isEmpty, "the next desktop inherits \(left)")
        }

        /// A plane decodes a client's video into the colors it stands for: the
        /// display gets for one sample what it gets for the same color in
        /// R'G'B', whatever matrix, range and depth the client declares, and
        /// something else for the color a step away. Every picture is one
        /// color, all of them about as dark, and each decodes to whole 10-bit
        /// codes, so nothing rounds differently.
        @Test func videoReachesTheScreenInItsColors() async throws {
            let configuration =
                #"{"outputs": ["#
                + Self.connectedConnectors().map { #"{"name": "\#($0)", "scale": 1}"# }
                .joined(separator: ", ") + "]}"
            try await TestSession.run(configuration: configuration) { session in
                try await session.awaitMilestone("shellReady")
                let output = try #require(try session.outputs().first(where: \.enabled))
                let window = try VideoWindow(
                    session, card: "/dev/dri/" + Self.card(of: output.name),
                    width: Int(output.width), height: Int(output.height))
                /// What the display gets once the picture just shown is there.
                @MainActor func picture() async throws -> UInt32 {
                    try window.answer()
                    try await Task.sleep(for: .milliseconds(150))
                    // The driver fails some queries.
                    for _ in 0..<20 {
                        if let checksum = try Self.checksum(of: output.name) {
                            return checksum
                        }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    throw TestSessionFailure("\(output.name) tells no checksum")
                }
                try window.show(SIMD3(200, 210, 230))
                _ = try await session.awaitWindow { $0.title == VideoWindow.title }
                // It fills the screen with the frame that answers it.
                try window.answer()
                try window.show(SIMD3(200, 210, 230))
                _ = try await session.awaitWindow {
                    $0.title == VideoWindow.title && $0.fullscreen && !$0.animating
                }
                // The picture it came to rest with was composed on the way.
                try window.show(SIMD3(200, 210, 230))
                try #require(
                    try await Self.directScanout(session, output.id),
                    "\(output.name) composed RGB: \(Self.scanoutLines(session.log))")
                var wrong: [String] = []
                for (index, encoding) in VideoEncoding.all.enumerated() {
                    let muted = [SIMD3(180, 220, 260), SIMD3(250, 205, 190)][index % 2]
                    let (sample, color) = encoding.sample(near: muted)
                    try window.show(color)
                    let expected = try await picture()
                    try window.show(sample, as: encoding)
                    let shown = try await picture()
                    let direct = try #require(
                        try session.frames().first { $0.output == output.id }
                    ).directScanout
                    try window.show(color &+ SIMD3(0, 4, 0))
                    let apart = try await picture()
                    TestSession.report(
                        "\(encoding) \(sample) as \(color): direct \(direct), "
                            + "shown \(shown), R'G'B' \(expected), a step away \(apart)")
                    if !direct || shown != expected || apart == expected {
                        wrong.append("\(encoding)")
                    }
                }
                #expect(wrong.isEmpty, "\(wrong): \(Self.scanoutLines(session.log))")
            }
            let left = try Self.colorLeftOnTheDisplays()
            #expect(left.isEmpty, "the next desktop inherits \(left)")
        }

        /// Under night light a fullscreen kitty still scans out directly: the
        /// primary plane's color pipeline warms it. Each connected display is
        /// characterized by an sRGB profile with gamma 2.2, so night light is
        /// a scale of each channel and the encoding needs the pipeline's LUT,
        /// whatever its EDID reports. Without writeback on this GPU, the
        /// values are the GPU lane's to check on vkms; this checks the driver
        /// takes the pipeline the solver programs.
        @Test func underNightLightAFullscreenKittyScansOutThroughThePlane() async throws {
            let profile = FileManager.default.temporaryDirectory
                .appendingPathComponent("nucleus-srgb-\(getpid()).icc")
            try Data(DisplayProfile.sRGB.bytes).write(to: profile)
            defer { try? FileManager.default.removeItem(at: profile) }
            let outputs = Self.connectedConnectors().map {
                #"{"name": "\#($0)", "color_profile": "\#(profile.path)"}"#
            }
            try await TestSession.run(
                configuration: #"""
                    {"night_light": {"enabled": true, "temperature": 3000},
                     "outputs": [\#(outputs.joined(separator: ", "))]}
                    """#
            ) { session in
                _ = try Kitty.launch(
                    in: session, title: "seat-plane-color", command: Self.busyShell(every: 0.02),
                    options: Self.everyFrame, startAs: "fullscreen")
                let window = try await session.awaitWindow {
                    $0.title == "seat-plane-color" && $0.fullscreen && !$0.animating
                }
                let output = try #require(window.output)
                let scanning = try await Self.directScanout(session, output)
                #expect(
                    scanning,
                    "\(output) composed kitty under night light: \(Self.scanoutLines(session.log))")
            }
        }

        /// On a connector that can vary its refresh, a fullscreen client
        /// drawing below the display's fastest rate is shown at its own
        /// cadence rather than at the display's fixed refreshes.
        @Test func aSlowFullscreenClientIsShownAtItsOwnCadence() async throws {
            try await TestSession.run { session in
                let capable = try session.outputs().filter { $0.enabled && $0.adaptiveSyncCapable }
                guard let target = capable.first else {
                    try Test.cancel("no connected output can vary its refresh rate")
                }
                _ = try Kitty.launch(
                    in: session, title: "seat-vrr", command: Self.busyShell(every: 0.02),
                    options: Self.everyFrame, startAs: "fullscreen")
                let window = try await session.awaitWindow {
                    $0.title == "seat-vrr" && $0.fullscreen && !$0.animating
                }
                let output = try #require(window.output)
                try #require(
                    output == target.id, "kitty went fullscreen on \(output), not \(target.name)")
                _ = try await Self.await(seconds: 5) {
                    try session.frames().first { $0.output == output }?.variableRefresh == true
                }
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                try await Task.sleep(for: .seconds(2))
                let presented = recorder.stop().compactMap { event -> ControlPresentation? in
                    guard event.kind == .framePresented, event.output == output else { return nil }
                    return event.presentation
                }
                let times = presented.map(\.presentationNanoseconds).sorted()
                let gaps = zip(times.dropFirst(), times).map { Double($0 - $1) / 1e6 }.sorted()
                try #require(gaps.count >= 20, "\(gaps.count + 1) frames in 2 s")
                let median = gaps[gaps.count / 2]
                let fastest = 1e6 / Double(max(1, target.mode.refreshMillihertz))
                // A fixed refresh shows a 50 Hz client at whole refreshes; a
                // variable one at the client's own interval between them.
                let nearestWhole = (median / fastest).rounded() * fastest
                let variable = try session.frames().first { $0.output == output }?.variableRefresh
                #expect(
                    abs(median - nearestWhole) > 1.5,
                    "median interval \(median) ms sits on the \(fastest) ms refresh grid; variable refresh \(variable ?? false)"
                )
            }
        }

        /// An output the configuration runs in HDR10 signals it to its
        /// display: read back from the kernel, its connector's colorimetry
        /// is BT.2020 and its HDR metadata carries ST 2084 and the display's
        /// peak; SDR white sits at 203 cd/m². It switches the display into HDR,
        /// so it runs only for someone who started it at the machine.
        @Test(.enabled(if: TestSession.attended, "switches the display into HDR"))
        func anHDR10DisplaySignalsHDR10() async throws {
            let connectors = Self.connectedConnectors()
            try #require(!connectors.isEmpty, "no connected connector in /sys/class/drm")
            let configuration =
                #"{"outputs": ["#
                + connectors.map { #"{"name": "\#($0)", "hdr": true}"# }
                .joined(separator: ", ") + "]}"
            try await TestSession.run(configuration: configuration) { session in
                try await session.awaitMilestone("shellReady")
                let outputs = try session.outputs().filter(\.enabled)
                guard let output = outputs.first(where: { $0.color.contains("in HDR10") }) else {
                    let reasons = outputs.map { "\($0.name): \($0.hdrError ?? $0.color)" }
                    if outputs.allSatisfy({ $0.hdrError?.contains("does not support") == true }) {
                        try Test.cancel("no connected display supports HDR10: \(reasons)")
                    }
                    Issue.record("no output runs in HDR10: \(reasons)")
                    return
                }
                try await session.awaitQuiet(output.id, quiet: 1)
                let kernel = try #require(
                    Self.kernelColor(of: output.name), "no kernel connector \(output.name)")
                #expect(kernel.colorspace == "BT2020_RGB", "\(kernel)")
                let metadata = try #require(kernel.hdrMetadata, "no HDR_OUTPUT_METADATA")
                // The infoframe's EOTF is ST 2084 and its peak the display's.
                #expect(metadata.count >= 30 && metadata[4] == 2, "\(metadata)")
                let peak = Int(metadata[22]) | Int(metadata[23]) << 8
                #expect(output.color.contains("–\(peak) cd/m²"), "peak \(peak): \(output.color)")
                #expect(output.color.contains("white 203"), "\(output.color)")
                let attached = session.log.split(separator: "\n").filter {
                    $0.contains("[renderer-drm]") && $0.contains(": attached ")
                        && $0.contains("hdr10")
                }
                #expect(
                    attached.contains { Self.fields(of: String($0))["scanout"] == "AB30" },
                    "\(attached)")
            }
        }

        /// The display device of connector `name`.
        private static func card(of name: String) throws -> String {
            let entries = try FileManager.default.contentsOfDirectory(atPath: "/sys/class/drm")
            let entry = try #require(
                entries.first { $0.hasPrefix("card") && $0.hasSuffix("-\(name)") })
            return String(entry.split(separator: "-")[0])
        }

        /// The display controller's checksum of the picture it blends for
        /// connector `name`, before its dithering makes each frame differ.
        /// Only NVIDIA's driver tells one; nil elsewhere.
        private static func checksum(of name: String) throws -> UInt32? {
            let card = try card(of: name)
            let entry = "\(card)-\(name)"
            let fd = unsafe open("/dev/dri/" + card, O_RDONLY | O_CLOEXEC)
            try #require(fd >= 0)
            defer { close(fd) }
            let connector = try #require(
                UInt32(
                    try String(
                        contentsOfFile: "/sys/class/drm/\(entry)/connector_id", encoding: .utf8
                    )
                    .trimmingCharacters(in: .whitespacesAndNewlines)))
            let state = try unsafe #require(drmModeGetConnectorCurrent(fd, connector))
            defer { unsafe drmModeFreeConnector(state) }
            let encoder = try unsafe #require(
                drmModeGetEncoder(fd, state.pointee.encoder_id))
            defer { unsafe drmModeFreeEncoder(encoder) }
            // DRM_IOCTL_NVIDIA_GET_CRTC_CRC32_V2: the pipeline's number, then
            // a checksum and whether it is one for the blended planes first.
            let request = UInt(3 << 30 | 28 << 16 | 0x64 << 8 | 0x4c)
            var words = [UInt32](repeating: 0, count: 7)
            words[0] = unsafe encoder.pointee.crtc_id
            let read = words.withUnsafeMutableBytes {
                unsafe ioctl(fd, request, $0.baseAddress!)
            }
            return read == 0 && words[2] & 0xff != 0 ? words[1] : nil
        }

        /// The names of the connectors with a display plugged in.
        static func connectedConnectors() -> [String] {
            let entries =
                (try? FileManager.default.contentsOfDirectory(atPath: "/sys/class/drm")) ?? []
            return entries.filter { entry in
                entry.hasPrefix("card") && entry.contains("-")
                    && (try? String(
                        contentsOfFile: "/sys/class/drm/\(entry)/status", encoding: .utf8))?
                        .hasPrefix("connected") == true
            }
            .map { String($0[$0.index(after: $0.firstIndex(of: "-")!)...]) }
            .filter { !$0.hasPrefix("Writeback") }
            .sorted()
        }

        /// The color programs the kernel holds on any plane or CRTC of a
        /// display device, as `property=value`: what a program that sets no
        /// colors of its own shows through.
        private static func colorLeftOnTheDisplays() throws -> [String] {
            let neutral: [String: UInt64] = [
                "COLOR_PIPELINE": 0, "NV_CRTC_REGAMMA_TF": 0, "NV_CRTC_REGAMMA_LUT": 0,
                "NV_CRTC_REGAMMA_DIVISOR": 1 << 32, "NV_PLANE_DEGAMMA_TF": 0,
                "NV_PLANE_DEGAMMA_LUT": 0, "NV_PLANE_DEGAMMA_MULTIPLIER": 1 << 32,
                "NV_PLANE_LMS_CTM": 0, "NV_PLANE_LMS_TO_ITP_CTM": 0, "NV_PLANE_TMO_LUT": 0,
                "NV_PLANE_ITP_TO_LMS_CTM": 0, "NV_PLANE_BLEND_CTM": 0,
            ]
            var left: [String] = []
            let cards = Set(
                try FileManager.default.contentsOfDirectory(atPath: "/sys/class/drm")
                    .filter { $0.hasPrefix("card") && $0.contains("-") }
                    .map { String($0.split(separator: "-")[0]) })
            for card in cards.sorted() {
                let fd = unsafe open("/dev/dri/" + card, O_RDONLY | O_CLOEXEC)
                guard fd >= 0 else { continue }
                defer { close(fd) }
                _ = drmSetClientCap(fd, UInt64(DRM_CLIENT_CAP_UNIVERSAL_PLANES), 1)
                _ = drmSetClientCap(fd, UInt64(DRM_CLIENT_CAP_ATOMIC), 1)
                _ = drmSetClientCap(fd, 7, 1)  // DRM_CLIENT_CAP_PLANE_COLOR_PIPELINE
                var objects: [(id: UInt32, kind: UInt32)] = []
                if let planes = unsafe drmModeGetPlaneResources(fd) {
                    for index in 0..<Int(unsafe planes.pointee.count_planes) {
                        objects.append(
                            (unsafe planes.pointee.planes[index], UInt32(DRM_MODE_OBJECT_PLANE)))
                    }
                    unsafe drmModeFreePlaneResources(planes)
                }
                if let resources = unsafe drmModeGetResources(fd) {
                    for index in 0..<Int(unsafe resources.pointee.count_crtcs) {
                        objects.append(
                            (unsafe resources.pointee.crtcs[index], UInt32(DRM_MODE_OBJECT_CRTC)))
                    }
                    unsafe drmModeFreeResources(resources)
                }
                for object in objects {
                    guard
                        let properties = unsafe drmModeObjectGetProperties(
                            fd, object.id, object.kind)
                    else { continue }
                    defer { unsafe drmModeFreeObjectProperties(properties) }
                    for index in 0..<Int(unsafe properties.pointee.count_props) {
                        guard
                            let property = unsafe drmModeGetProperty(
                                fd, properties.pointee.props[index])
                        else { continue }
                        defer { unsafe drmModeFreeProperty(property) }
                        var rawName = unsafe property.pointee.name
                        let name = withUnsafeBytes(of: &rawName) { bytes in
                            unsafe String(
                                cString: bytes.bindMemory(to: CChar.self).baseAddress!)
                        }
                        let value = unsafe properties.pointee.prop_values[index]
                        if let expected = neutral[name], value != expected {
                            left.append("\(card) \(object.id) \(name)=\(value)")
                        }
                    }
                }
            }
            return left
        }

        /// What the kernel holds for connector `name`'s colorimetry and HDR
        /// metadata, read without DRM master.
        private static func kernelColor(
            of name: String
        ) -> (colorspace: String?, hdrMetadata: [UInt8]?)? {
            let entries =
                (try? FileManager.default.contentsOfDirectory(atPath: "/sys/class/drm")) ?? []
            guard
                let entry = entries.first(where: {
                    $0.hasPrefix("card") && $0.hasSuffix("-\(name)")
                }),
                let text = try? String(
                    contentsOfFile: "/sys/class/drm/\(entry)/connector_id", encoding: .utf8),
                let connector = UInt32(text.trimmingCharacters(in: .whitespacesAndNewlines))
            else { return nil }
            let node = "/dev/dri/" + entry.split(separator: "-")[0]
            let fd = unsafe open(node, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            _ = drmSetClientCap(fd, UInt64(DRM_CLIENT_CAP_ATOMIC), 1)
            guard
                let properties = unsafe drmModeObjectGetProperties(
                    fd, connector, UInt32(DRM_MODE_OBJECT_CONNECTOR))
            else { return nil }
            defer { unsafe drmModeFreeObjectProperties(properties) }
            var colorspace: String?
            var hdrMetadata: [UInt8]?
            for index in 0..<Int(unsafe properties.pointee.count_props) {
                guard let property = unsafe drmModeGetProperty(fd, properties.pointee.props[index])
                else { continue }
                defer { unsafe drmModeFreeProperty(property) }
                var rawName = unsafe property.pointee.name
                let propertyName = withUnsafeBytes(of: &rawName) { bytes in
                    unsafe String(cString: bytes.bindMemory(to: CChar.self).baseAddress!)
                }
                let value = unsafe properties.pointee.prop_values[index]
                switch propertyName {
                case "Colorspace":
                    for entry in 0..<Int(unsafe property.pointee.count_enums) {
                        var enumeration = unsafe property.pointee.enums[entry]
                        guard enumeration.value == value else { continue }
                        colorspace = withUnsafeBytes(of: &enumeration.name) { bytes in
                            unsafe String(cString: bytes.bindMemory(to: CChar.self).baseAddress!)
                        }
                    }
                case "HDR_OUTPUT_METADATA" where value != 0:
                    guard let blob = unsafe drmModeGetPropertyBlob(fd, UInt32(value)) else {
                        continue
                    }
                    defer { unsafe drmModeFreePropertyBlob(blob) }
                    hdrMetadata = unsafe Array(
                        UnsafeRawBufferPointer(
                            start: blob.pointee.data, count: Int(blob.pointee.length)))
                default:
                    break
                }
            }
            return (colorspace, hdrMetadata)
        }

        /// A physical connector unplugged and plugged back while the session
        /// runs: the session survives with no output, and its window returns
        /// to the connector, which presents again. Needs the user at the
        /// machine, who reads the request in kitty.
        @Test(.enabled(if: TestSession.attended, "needs the user at the machine"))
        func aPhysicalConnectorUnpluggedAndPluggedBack() async throws {
            try await TestSession.run { session in
                let connector = try #require(try session.outputs().first(where: \.enabled))
                _ = try Kitty.launch(
                    in: session, title: "seat-hotplug",
                    command: [
                        "sh", "-c",
                        "printf 'Unplug %s, wait for its picture to go, then plug it back in.\\n' \(connector.name); sleep 600",
                    ])
                let window = try await session.awaitWindow { $0.title == "seat-hotplug" }
                let gone = try await Self.await(seconds: 180) {
                    try !session.outputs().contains { $0.name == connector.name && $0.enabled }
                }
                try #require(gone, "\(connector.name) stayed connected for 3 minutes")
                #expect(session.isRunning)
                let back = try await Self.await(seconds: 180) {
                    try session.outputs().contains { $0.name == connector.name && $0.enabled }
                }
                try #require(back, "\(connector.name) did not come back in 3 minutes")
                let returned = try #require(
                    try session.outputs().first { $0.name == connector.name })
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                session.pointer.move(dx: 10, dy: 10)
                _ = try await recorder.awaitEvent(timeoutSeconds: 3) {
                    $0.kind == .framePresented && $0.output == returned.id
                }
                _ = recorder.stop()
                let after = try #require(try session.windows().first { $0.id == window.id })
                #expect(after.output == returned.id)
            }
        }

        /// kitty options that draw every frame its shell asks for at once.
        private static let everyFrame = ["repaint_delay=0", "input_delay=0", "sync_to_monitor=no"]

        /// A shell printing a character every `seconds`, so kitty draws at
        /// that rate.
        private static func busyShell(every seconds: Double) -> [String] {
            ["sh", "-c", "while :; do printf x; sleep \(seconds); done"]
        }

        /// The `key=value` fields of an attach line.
        private static func fields(of line: String) -> [String: String] {
            var fields: [String: String] = [:]
            for field in line.split(separator: " ") {
                guard let equals = field.firstIndex(of: "=") else { continue }
                fields[String(field[..<equals])] = String(field[field.index(after: equals)...])
            }
            return fields
        }

        /// The OpenGL, EGL, and GBM libraries `pid` has mapped: which driver
        /// it renders with.
        private static func graphicsLibraries(of pid: pid_t) -> [String] {
            let maps = (try? String(contentsOfFile: "/proc/\(pid)/maps", encoding: .utf8)) ?? ""
            let paths = maps.split(separator: "\n").compactMap { line -> String? in
                guard let slash = line.firstIndex(of: "/") else { return nil }
                let path = String(line[slash...])
                let name = path.split(separator: "/").last.map(String.init) ?? path
                let graphics = ["EGL", "GL", "gbm", "swrast", "llvmpipe", "dri", "nvidia"]
                return graphics.contains { name.contains($0) } ? path : nil
            }
            return Array(Set(paths)).sorted()
        }

        /// The log's scanout decisions, for a failure's report.
        private static func scanoutLines(_ log: String) -> String {
            log.split(separator: "\n").filter { $0.lowercased().contains("scanout") }.suffix(20)
                .joined(separator: "\n")
        }

        /// Poll `condition` until it holds or `seconds` pass; whether it held.
        private static func await(
            seconds: Double, _ condition: () throws -> Bool
        ) async throws -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if try condition() { return true }
                try await Task.sleep(for: .milliseconds(50))
            }
            return try condition()
        }
    }
}
