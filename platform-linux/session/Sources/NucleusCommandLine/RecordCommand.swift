import ArgumentParser
import Foundation
import Glibc
import NucleusControlClient
import NucleusControlProtocol
import NucleusPresentation
import NucleusSynchronization
import Synchronization

/// What a recording directory's `timeline.json` holds: each recorded frame's
/// place in `frames.bgra` and the presentation that showed it, beside the
/// session's events while it recorded.
struct RecordingTimeline: Codable {
    struct Frame: Codable {
        /// The frame's position in `frames.bgra`: it starts at
        /// `index * stride * height`.
        var index: Int
        /// The output's number for the frame; a gap counts frames the
        /// recording lost.
        var frame: UInt64
        var presentation: ControlPresentation?
        var directScanout: Bool
    }

    var output: OutputID
    var width: UInt32
    var height: UInt32
    var stride: UInt32
    /// Each pixel's bytes in `frames.bgra`: blue, green, red, alpha.
    var pixelFormat: String
    var frames: [Frame]
    /// Frames the output showed between the first and last recorded that
    /// the recording lost.
    var lostFrames: UInt64
    var events: [ControlEvent]
}

/// Set by SIGINT and SIGTERM: the recording stops and writes what it has.
private let recordingInterrupted = Atomic<Bool>(false)

struct Record: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Record every frame an output shows into a directory.",
        discussion: """
            Writes `frames.bgra`, the frames' rows back to back, and \
            `timeline.json`, each frame's presentation beside the session's \
            events. A reader that falls behind loses frames, which the frame \
            numbers count; the compositor never waits for it. Stops after \
            --seconds, or on an interrupt. `ffmpeg -f rawvideo -pixel_format \
            bgra -video_size <width>x<height> -i frames.bgra` reads the frames.
            """)

    @Argument(help: "The output's ID, as `nucleus msg outputs --json` reports it.")
    var output: UInt64

    @Argument(help: "The directory to write; it is created and must not exist.")
    var directory: String

    @Option(help: "The recording's width in pixels; 0 records at the output's size.")
    var width: UInt32 = ControlRecordRequest.defaultWidth

    @Option(help: "How many frames the recording may hold before it loses frames.")
    var slots: UInt32 = ControlRecordRequest.defaultSlots

    @Option(help: "Stop after this many seconds; 0 records until interrupted.")
    var seconds: Double = 0

    func run() throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: directory) else {
            throw ValidationError("\(directory) exists; name a new directory")
        }
        try manager.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let framesPath = directory + "/frames.bgra"
        let frames = unsafe open(framesPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        guard frames >= 0 else { throw ValidationError("cannot write \(framesPath)") }
        defer { close(frames) }

        let client: ControlClient
        do {
            client = try ControlClient()
        } catch {
            throw ValidationError(error.message)
        }
        let events = EventLog(client: client)
        try events.start()

        signal(SIGINT) { _ in recordingInterrupted.store(true, ordering: .relaxed) }
        signal(SIGTERM) { _ in recordingInterrupted.store(true, ordering: .relaxed) }
        let deadline = seconds > 0 ? Date().addingTimeInterval(seconds) : nil
        var recorded: [RecordingTimeline.Frame] = []
        var started: ControlRecording?
        var writeFailed = false
        let ended: ControlFailure?
        do {
            ended = try client.record(
                ControlRecordRequest(
                    output: OutputID(rawValue: output), width: width, slots: slots),
                shouldContinue: {
                    !recordingInterrupted.load(ordering: .relaxed)
                        && deadline.map { Date() < $0 } ?? true
                },
                onStarted: { started = $0.recording }
            ) { frame, ring in
                let rows = unsafe ring.rows(frame.slot)
                guard unsafe Self.write(rows, to: frames) else {
                    writeFailed = true
                    return false
                }
                recorded.append(
                    RecordingTimeline.Frame(
                        index: recorded.count, frame: frame.frame,
                        presentation: frame.presentation, directScanout: frame.directScanout))
                return !recordingInterrupted.load(ordering: .relaxed)
                    && deadline.map { Date() < $0 } ?? true
            }
        } catch {
            throw ValidationError(error.message)
        }
        if writeFailed { throw ValidationError("cannot write \(framesPath)") }
        if let ended { throw failure(ended) }
        guard let started else { return }

        let lost =
            zip(recorded, recorded.dropFirst()).reduce(UInt64(0)) {
                $0 + ($1.1.frame &- $1.0.frame &- 1)
            }
        let timeline = RecordingTimeline(
            output: started.output, width: started.width, height: started.height,
            stride: started.stride, pixelFormat: "bgra", frames: recorded, lostFrames: lost,
            events: events.take())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        guard
            manager.createFile(
                atPath: directory + "/timeline.json", contents: try encoder.encode(timeline))
        else { throw ValidationError("cannot write \(directory)/timeline.json") }
        print(
            "recorded \(recorded.count) frames of \(started.width)x\(started.height), "
                + "lost \(lost), into \(directory)")
    }

    private static func write(_ rows: UnsafeRawBufferPointer, to descriptor: Int32) -> Bool {
        var written = 0
        while written < rows.count {
            let result = unsafe Glibc.write(
                descriptor, rows.baseAddress! + written, rows.count - written)
            if result < 0, errno == EINTR { continue }
            guard result > 0 else { return false }
            written += result
        }
        return true
    }

    private func failure(_ failure: ControlFailure) -> ValidationError {
        ValidationError("compositor [\(failure.code.rawValue)]: \(failure.message)")
    }
}

/// The session's events, streamed on a thread of their own while a
/// recording runs.
private final class EventLog: Sendable {
    private let client: ControlClient
    private let events = Lock<[ControlEvent]>([])
    private let failure = Lock<String?>(nil)

    init(client: ControlClient) {
        self.client = client
    }

    /// Start watching, returning once the session streams events.
    func start() throws {
        let watching = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            do throws(ControlClientError) {
                let ended = try client.watch(
                    ControlWatch(), onWatching: { watching.signal() }
                ) { event in
                    events.withLock { $0.append(event) }
                    return true
                }
                if let ended { failure.withLock { $0 = ended.message } }
            } catch {
                failure.withLock { $0 = error.message }
            }
            watching.signal()
        }
        thread.start()
        watching.wait()
        if let message = failure.withLock({ $0 }) {
            throw ValidationError("cannot watch the session's events: \(message)")
        }
    }

    /// The events so far.
    func take() -> [ControlEvent] {
        events.withLock { $0 }
    }
}
