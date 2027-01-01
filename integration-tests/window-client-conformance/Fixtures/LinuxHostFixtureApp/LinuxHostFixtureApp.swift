// An ordinary `@main` application that the Linux host gate launches against a
// test compositor. It reports, once per line on standard output, what a real
// application can observe of its presentation: the frames it was asked to
// draw, its window's configured size, the scale its window renders at, and
// whether its main-actor code runs on the main thread. With
// `BITMEADOW_FIXTURE_SECOND_WINDOW` set it opens a second window, and each line
// names the window it reports. With `BITMEADOW_FIXTURE_WIDE_GAMUT` set its
// marker is Display P3 red, outside sRGB, from frame 40 to frame 100. A
// display headroom above one is reported once per change, as
// `headroom <value> window <name>`. With `BITMEADOW_FIXTURE_LATE_VIEW` set its
// window draws once and goes idle until SIGUSR1 lets a task add the reporting view, named
// `late`, after printing `adding late view`. With `BITMEADOW_FIXTURE_CONTENT`
// set its window shows text, an image, curves and shadows, and prints
// `content rests` once nothing in it moves. Set to `at-rest`, nothing in it
// ever does. With `--list` it shows a list of
// 10,000 rows and reports each time it comes to rest. With `--spring` a click
// starts a spring and then stops the application for half a second. With
// `--two-pictures` it goes fullscreen and draws two pictures in turn, one each
// frame. With `--scene` it goes fullscreen and moves the named part of a scene
// one step a frame. It rests partway until `SIGUSR1` and for good at the end,
// and prints `scene moves` and `scene rests` with the step and the time.

import Foundation
import Bitmeadow
import RendererScenes

@main
struct LinuxHostFixtureApp: App {
    var body: some Scene {
        WindowGroup("Linux host fixture") {
            if CommandLine.arguments.contains("--frame-response") {
                FrameResponseView()
            } else if CommandLine.arguments.contains("--spring") {
                SpringView()
            } else if CommandLine.arguments.contains("--two-pictures") {
                TwoPicturesView()
            } else if CommandLine.arguments.contains("--list") {
                ScrollingList(options: .init(arguments: CommandLine.arguments))
            } else if let name = CommandLine.arguments.firstIndex(of: "--scene") {
                if let variant = MutationWindow.Variant(rawValue: CommandLine.arguments[name + 1]) {
                    MutationWindow(variant)
                } else {
                    MovingScene(part: .init(rawValue: CommandLine.arguments[name + 1])!)
                }
            } else if ProcessInfo.processInfo.environment["BITMEADOW_FIXTURE_LATE_VIEW"] != nil {
                LateContentView()
            } else if let content = ProcessInfo.processInfo.environment["BITMEADOW_FIXTURE_CONTENT"]
            {
                ContentView(isAtRest: content == "at-rest")
            } else {
                FixtureRootView(name: "first")
            }
        }
        if ProcessInfo.processInfo.environment["BITMEADOW_FIXTURE_SECOND_WINDOW"] != nil {
            WindowGroup("Linux host fixture second") {
                FixtureRootView(name: "second")
            }
        }
    }
}

/// Session probe. Only one input is outstanding. The second handler delays
/// publication and the third publishes a new SkSL effect. The two colors are
/// muted and nearly equal in brightness, so nothing flashes on a display
/// someone watches.
@MainActor
private final class FrameResponseView: View {
    private let timing = WindowTimingFixture()
    private var sequence = 0

    override func handleEvent(_ event: Event) -> EventHandling {
        guard event.type == .pointerDown else { return super.handleEvent(event) }
        let start = DispatchTime.now().uptimeNanoseconds
        sequence += 1
        timing?.changed(sequence, at: event.timestampNanoseconds)
        if sequence == 2 { Thread.sleep(forTimeInterval: 0.5) }
        setNeedsDisplay()
        let end = DispatchTime.now().uptimeNanoseconds
        FileHandle.standardOutput.write(Data("response \(sequence) \(start) \(end)\n".utf8))
        return .handled
    }

    override func draw(in context: GraphicsContext) {
        let color =
            sequence.isMultiple(of: 2) ? Color(0.20, 0.21, 0.24, 1) : Color(0.24, 0.21, 0.20, 1)
        if sequence == 3 {
            let shader = Shader(
                sksl: "uniform float4 tint; half4 main(float2 p) { return half4(tint); }",
                arguments: [.color(color)])
            context.fill(bounds, with: .shader(shader, bounds: bounds))
        } else {
            context.fill(bounds, with: .color(color))
        }
    }
}

/// Two pictures in turn, one each frame, so every buffer the window rotates
/// is drawn and shown and the display shows no third picture. They differ in
/// one small block by one step of gray, which nobody watching sees.
@MainActor
private final class TwoPicturesView: View {
    private let block = View()
    private var rotation: FrameRequest?
    private var held = 0
    private var isSecond = false
    private var frames = 0

    override init() {
        super.init()
        backgroundColor = Color(0.10, 0.11, 0.13, 1)
        addSubview(block)
        block.frame = Rect(x: 40, y: 40, width: 16, height: 16)
        rotation = requestFrames { [weak self] _ in self?.turn() }
    }

    // Stop continuous rotation on the first click. A held image changes
    // only when the test asks, so a checksum read can take as long as needed.
    override func handleEvent(_ event: Event) -> EventHandling {
        guard event.type == .pointerDown, CommandLine.arguments.contains("--hold-on-click")
        else { return super.handleEvent(event) }
        rotation?.cancel()
        rotation = nil
        held += 1
        let start = DispatchTime.now().uptimeNanoseconds
        block.frame = Rect(x: 80 + Double(held % 3) * 64, y: 80, width: 32, height: 32)
        block.backgroundColor = Color(0.16, 0.16, 0.16, 1)
        FileHandle.standardOutput.write(Data("held \(held) \(start)\n".utf8))
        return .handled
    }

    private func turn() {
        frames += 1
        if frames == 30 { window?.toggleFullScreen() }
        isSecond.toggle()
        let gray: Float = isSecond ? 0.164 : 0.16
        block.backgroundColor = Color(gray, gray, gray, 1)
    }
}

/// Loads its content the way an application does: from a task that finishes
/// while the window is idle, with no event to carry the change.
@MainActor
private final class LateContentView: View {
    private let completion = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)

    override init() {
        super.init()
        backgroundColor = Color(0.1, 0.2, 0.3, 1)
        signal(SIGUSR1, SIG_IGN)
        completion.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                FileHandle.standardOutput.write(Data("adding late view\n".utf8))
                let content = uiContext.construct { FixtureRootView(name: "late") }
                content.frame = bounds
                addSubview(content)
            }
        }
        completion.resume()
    }

    isolated deinit { completion.cancel() }
}

@MainActor
final class FixtureRootView: View {
    private let name: String
    private let marker = View()
    private var frames = 0
    private var headroom: Float = 1

    init(name: String) {
        self.name = name
        super.init()
        backgroundColor = Color(0.1, 0.2, 0.3, 1)
        marker.backgroundColor = Color(0.9, 0.5, 0.1, 1)
        addSubview(marker)
        requestFrames { [weak self] time in
            self?.frameDidArrive(at: time)
        }
    }

    override func layout() {
        super.layout()
        marker.frame = Rect(x: 16 + Double(frames % 32), y: 16, width: 64, height: 64)
    }

    private static let showsWideGamut =
        ProcessInfo.processInfo.environment["BITMEADOW_FIXTURE_WIDE_GAMUT"] != nil

    private func frameDidArrive(at time: FrameTime) {
        let callback = DispatchTime.now().uptimeNanoseconds
        frames += 1
        if Self.showsWideGamut {
            marker.backgroundColor =
                (40..<100).contains(frames)
                ? Color(r: 1, g: 0, b: 0, a: 1, in: .displayP3) : Color(0.9, 0.5, 0.1, 1)
        }
        // Moving content keeps frames coming, as an animating app would.
        setNeedsLayout()
        let size = bounds.size
        let scale = window?.surfaceAssociation?.transform.backingScaleFactor.value ?? 0
        let thread = Thread.isMainThread ? "main" : "worker"
        if let current = window?.windowScene?.displayHeadroom.current, current != headroom {
            headroom = current
            FileHandle.standardOutput.write(Data("headroom \(current) window \(name)\n".utf8))
        }
        // Unbuffered, so the harness reads each frame as it happens.
        FileHandle.standardOutput.write(
            Data(
                "frame \(frames) size \(Int(size.width))x\(Int(size.height)) scale \(scale) thread \(thread) window \(name) time \(time.targetPresentationNanoseconds) callback \(callback) interval \(time.refreshIntervalNanoseconds ?? 0)\n"
                    .utf8))
    }
}
