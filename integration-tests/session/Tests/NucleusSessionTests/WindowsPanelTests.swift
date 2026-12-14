import Foundation
import NucleusControlProtocol
import NucleusSessionTestSupport
import Testing

private struct WindowsPanel: Decodable {
    let directory: String
    let arguments: [String]
    let environment: [String]

    static let descriptor = ProcessInfo.processInfo.environment["NUCLEUS_WINDOWS_PANEL"]

    @MainActor
    func launch(in session: TestSession) async throws -> TestClient {
        // Resolve DISPLAY from a client of this session. Never inherit the
        // developer's display, Xauthority, home, or Wayland socket.
        let query = try session.launch("/usr/bin/printenv", arguments: ["DISPLAY"])
        let deadline = Date().addingTimeInterval(5)
        while query.log.isEmpty && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let display = query.log.trimmingCharacters(in: .whitespacesAndNewlines)
        guard display.first == ":", let number = UInt32(display.dropFirst()) else {
            throw TestSessionFailure("Missing session Xwayland display: \(query.report)")
        }
        let socket = "/tmp/.X11-unix/X\(number)"
        let bindings = arguments.map { $0 == "@socket@" ? socket : $0 }
        return try session.launch(
            "/usr/bin/env",
            arguments: ["-i", "DISPLAY=\(display)"] + environment + ["/usr/bin/bwrap"] + bindings)
    }

    // Compare the checked RGBA readback to the two BGRA output paths.
    // Nucleus rounds each window corner within a ten-point square.
    func differences(_ capture: TestCapture, x: Int, y: Int, expected: [UInt8]) -> (
        count: Int, peak: Int
    ) {
        var count = 0
        var peak = 0
        for row in 0..<224 {
            for column in 0..<384 {
                if (row < 10 || row >= 214) && (column < 10 || column >= 374) { continue }
                let start = (row * 384 + column) * 4
                let pixel = capture.color(x: x + column, y: y + row)
                let delta = max(
                    abs(Int(pixel.red) - Int(expected[start])),
                    abs(Int(pixel.green) - Int(expected[start + 1])),
                    abs(Int(pixel.blue) - Int(expected[start + 2])))
                if delta > 0 { count += 1 }
                peak = max(peak, delta)
            }
        }
        return (count, peak)
    }
}

extension SessionTests {
    @MainActor
    @Test(.kmsTier, .enabled(if: WindowsPanel.descriptor != nil))
    func windowsGraphiteThroughXwayland() async throws {
        let descriptor = try #require(WindowsPanel.descriptor)
        let panel = try JSONDecoder().decode(WindowsPanel.self, from: Data(descriptor.utf8))
        try await TestSession.run { session in
            let output = try #require(try session.outputs().first)
            let client = try await panel.launch(in: session)
            let files = FileManager.default
            var comparisons: [String] = []
            for base in [37, 67] {
                let ready = "\(panel.directory)/ready-\(base)"
                let deadline = Date().addingTimeInterval(40)
                while !files.fileExists(atPath: ready), client.isRunning, Date() < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                try #require(files.fileExists(atPath: ready), "Missing panel \(base)")
                let window = try await session.awaitWindow(timeoutSeconds: 5) {
                    $0.title == "DXGI probe" && $0.output == output.id && !$0.animating
                        && $0.frame.width == 384 && $0.frame.height == 224
                }
                try #require(output.scale == 1)
                let x = Int(window.frame.x) - Int(output.x)
                let y = Int(window.frame.y) - Int(output.y)
                let reference = URL(fileURLWithPath: "\(panel.directory)/panel-\(base + 31).rgba")
                let expected = Array(try Data(contentsOf: reference))
                try #require(expected.count == 384 * 224 * 4)
                for source in [ControlCaptureSource.composited, .writeback] {
                    let until = Date().addingTimeInterval(5)
                    while true {
                        let image = try session.capture(output.id, source: source)
                        try #require(
                            x >= 0 && y >= 0 && x + 384 <= image.width && y + 224 <= image.height)
                        let delta = panel.differences(image, x: x, y: y, expected: expected)
                        // Flat colors in vkms writeback varied by one level.
                        // Keep the pre-display compositor comparison exact.
                        if delta.peak <= (source == .writeback ? 1 : 0) {
                            let line =
                                "\(source) \(base) at \(x),\(y) differences \(delta.count) peak \(delta.peak)"
                            comparisons.append(line)
                            print(line)
                            break
                        }
                        guard Date() < until else {
                            throw TestSessionFailure(
                                "\(delta) pixel differences in \(source), \(image.keep(named: "windows-\(base)"))"
                            )
                        }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                }
                try Data().write(to: URL(fileURLWithPath: "\(panel.directory)/ack-\(base)"))
            }
            let deadline = Date().addingTimeInterval(10)
            while client.isRunning && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(!client.isRunning && client.log.contains("Graphite D3D12 complete"))
            try #require(files.fileExists(atPath: "\(panel.directory)/success"))
            let evidence = client.log.split(whereSeparator: \.isNewline).filter {
                $0.contains("0 errors,")
            }
            try #require(evidence.count == 16)
            try Data(comparisons.joined(separator: "\n").utf8).write(
                to: URL(fileURLWithPath: "\(panel.directory)/verified"))
        }
    }
}
