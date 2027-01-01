import Foundation
package import DesktopControlClient
package import ControlProtocol
package import BitmeadowPresentation

/// A frame a `TestRecorder` holds: the output's number for it, the
/// presentation that showed it, and its pixels.
package struct TestRecordedFrame: Sendable {
    package let frame: UInt64
    package let presentation: ControlPresentation?
    package let directScanout: Bool
    package let capture: TestCapture
}

/// A `record` on its own connection and thread, holding every frame an
/// output shows while a test acts on the session.
package final class TestRecorder: Sendable {
    private let state = State()

    /// Start recording `output` at `width` pixels wide, into a ring of
    /// `slots`. With `holdFirstFrame`, keep the first slot claimed while
    /// the output continues presenting, then verify it before returning it.
    package init(
        _ client: ControlClient, output: OutputID, width: UInt32 = 960, slots: UInt32 = 32,
        holdFirstFrame: Bool = false
    ) {
        let state = state
        state.holding = holdFirstFrame
        Thread {
            let result = Result { () throws(ControlClientError) -> ControlFailure? in
                try client.record(
                    ControlRecordRequest(output: output, width: width, slots: slots),
                    shouldContinue: { !state.lock.withLock { state.stopping } },
                    onStarted: { _ in state.lock.withLock { state.recording = true } }
                ) { frame, ring in
                    let recording = ring.recording
                    let captured = TestRecordedFrame(
                        frame: frame.frame, presentation: frame.presentation,
                        directScanout: frame.directScanout,
                        capture: TestCapture(
                            width: Int(recording.width), height: Int(recording.height),
                            stride: Int(recording.stride),
                            pixels: unsafe Array(ring.rows(frame.slot))))
                    return state.lock.withLock {
                        state.frames.append(captured)
                        if state.holding {
                            state.checking = true
                            while state.holding && !state.stopping { state.lock.wait() }
                            state.overwritten = unsafe !ring.rows(frame.slot).elementsEqual(
                                captured.capture.pixels)
                            state.checking = false
                            state.lock.broadcast()
                        }
                        return !state.stopping
                    }
                }
            }
            state.lock.withLock { state.ended = result }
        }.start()
    }

    deinit {
        state.lock.withLock {
            state.stopping = true
            state.lock.signal()
        }
    }

    private final class State: @unchecked Sendable {
        let lock = NSCondition()
        var holding = false
        var checking = false
        var overwritten = false
        var frames: [TestRecordedFrame] = []
        var recording = false
        var stopping = false
        var ended: Result<ControlFailure?, ControlClientError>?
    }

    /// Allow the reader thread to finish checking and return the held slot.
    package func releaseFirstFrame() {
        state.lock.withLock {
            state.holding = false
            state.lock.signal()
        }
    }

    /// Wait until the recording started: it holds every frame the output
    /// shows after this.
    @MainActor
    package func awaitRecording() async throws {
        let deadline = Date().addingTimeInterval(10)
        while !state.lock.withLock({ state.recording }) {
            if let ended = state.lock.withLock({ state.ended }) {
                throw TestSessionFailure("the recording ended before it started: \(ended)")
            }
            guard Date() < deadline else {
                throw TestSessionFailure("the recording did not start in 10 s")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Wait up to `timeoutSeconds` for a recorded frame `matching`.
    @MainActor
    package func awaitFrame(
        timeoutSeconds: Double = 5, _ matching: (TestRecordedFrame) -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !state.lock.withLock({ state.frames.contains(where: matching) }) {
            if let ended = state.lock.withLock({ state.ended }) {
                throw TestSessionFailure("the recording ended: \(ended)")
            }
            guard Date() < deadline else {
                throw TestSessionFailure("no recorded frame matched in \(timeoutSeconds) s")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Stop recording and return every frame recorded, oldest first. Throws
    /// when the session ended the recording.
    package func stop() throws -> [TestRecordedFrame] {
        try state.lock.withLock {
            state.stopping = true
            state.lock.broadcast()
            while state.checking { state.lock.wait() }
            if state.overwritten {
                throw TestSessionFailure(
                    "a claimed recording slot changed while the reader held it")
            }
            if case .success(let failure?) = state.ended {
                throw TestSessionFailure("the session ended the recording: \(failure.message)")
            }
            if case .failure(let error) = state.ended {
                throw TestSessionFailure("the recording failed: \(error.message)")
            }
            return state.frames
        }
    }
}

/// A recording a failing test leaves behind, under the temporary directory's
/// `bitmeadow-session-recordings`: its frames back to back in `frames.bgra`,
/// `timeline.json` of each frame's number and presentation beside the
/// session's events, `contact.ppm` of the frames around the failure, and
/// `recording.mp4` when `ffmpeg` is installed.
package enum TestRecordingArchive {
    package static let ffmpeg = "/usr/bin/ffmpeg"

    private struct Timeline: Encodable {
        struct Frame: Encodable {
            var index: Int
            var frame: UInt64
            var presentation: ControlPresentation?
            var directScanout: Bool
            var note: String?
        }

        var width: Int
        var height: Int
        var stride: Int
        var pixelFormat = "bgra"
        var frames: [Frame]
        var events: [ControlEvent]
    }

    /// Keep `frames` and `events` named `name`, with `notes` beside the
    /// frames they concern by index; the directory's path.
    @MainActor
    @discardableResult
    package static func keep(
        _ frames: [TestRecordedFrame], events: [ControlEvent], named name: String,
        notes: [Int: String] = [:]
    ) async -> String {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitmeadow-session-recordings")
        let directory = root.appendingPathComponent(
            String(name.map { $0.isLetter || $0.isNumber ? $0 : "-" }))
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let first = frames.first?.capture else { return directory.path }
        var bytes = Data()
        bytes.reserveCapacity(frames.count * first.pixels.count)
        for frame in frames { bytes.append(contentsOf: frame.capture.pixels) }
        try? bytes.write(to: directory.appendingPathComponent("frames.bgra"))
        let timeline = Timeline(
            width: first.width, height: first.height, stride: first.stride,
            frames: frames.enumerated().map { index, frame in
                Timeline.Frame(
                    index: index, frame: frame.frame, presentation: frame.presentation,
                    directScanout: frame.directScanout, note: notes[index])
            },
            events: events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try? encoder.encode(timeline).write(to: directory.appendingPathComponent("timeline.json"))
        let around = notes.keys.min() ?? 0
        let sheet = contactSheet(
            Array(frames[max(0, around - 4)..<min(frames.count, around + 12)]).map(\.capture))
        try? sheet.write(to: directory.appendingPathComponent("contact.ppm"))
        await encodeVideo(frames, in: directory, width: first.width, height: first.height)
        return directory.path
    }

    /// Up to sixteen frames at half size in rows of four, as a PPM.
    private static func contactSheet(_ captures: [TestCapture]) -> Data {
        guard let first = captures.first else { return Data() }
        let cellWidth = first.width / 2
        let cellHeight = first.height / 2
        let columns = 4
        let rows = (captures.count + columns - 1) / columns
        let width = cellWidth * columns
        let height = cellHeight * rows
        var pixels = [UInt8](repeating: 0x20, count: width * height * 3)
        for (index, capture) in captures.enumerated() {
            let originX = (index % columns) * cellWidth
            let originY = (index / columns) * cellHeight
            for y in 0..<cellHeight {
                for x in 0..<cellWidth {
                    let color = capture.color(x: x * 2, y: y * 2)
                    let offset = ((originY + y) * width + originX + x) * 3
                    pixels[offset] = color.red
                    pixels[offset + 1] = color.green
                    pixels[offset + 2] = color.blue
                }
            }
        }
        return Data(Array("P6\n\(width) \(height)\n255\n".utf8) + pixels)
    }

    /// Encode the frames as an H.264 mp4 at the rate they were presented.
    @MainActor
    private static func encodeVideo(
        _ frames: [TestRecordedFrame], in directory: URL, width: Int, height: Int
    ) async {
        guard FileManager.default.isExecutableFile(atPath: ffmpeg) else { return }
        // Several copies are in flight, each delivered as it lands, so the
        // frames' times can go back.
        let times = frames.compactMap(\.presentation?.presentationNanoseconds).sorted()
        let intervals = zip(times.dropFirst(), times).map { $0 - $1 }.sorted()
        let interval = intervals.isEmpty ? 16_666_667 : intervals[intervals.count / 2]
        let rate = max(1, Int((1e9 / Double(max(1, interval))).rounded()))
        guard
            let process = try? TestProcess(
                executable: ffmpeg,
                arguments: [
                    "-loglevel", "error", "-y", "-f", "rawvideo", "-pixel_format", "bgra",
                    "-video_size", "\(width)x\(height)", "-framerate", "\(rate)",
                    "-i", directory.appendingPathComponent("frames.bgra").path,
                    "-pix_fmt", "yuv420p", "-c:v", "libx264", "-crf", "18",
                    directory.appendingPathComponent("recording.mp4").path,
                ],
                environment: [:], log: directory.appendingPathComponent("ffmpeg.log"))
        else { return }
        if !(await process.wait(seconds: 60)) { await process.stop(grace: 1) }
    }
}
