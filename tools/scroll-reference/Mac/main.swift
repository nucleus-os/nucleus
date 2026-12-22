// Plays scripted trackpad and wheel events to an NSScrollView and writes each
// one beside where the view puts its content on every display refresh.
//
// The view takes only the release speed and the end from a flick's scripted
// glide, and works out the motion between them itself.
import AppKit

/// One scripted event. Positive deltas move the content down, toward its top.
struct Input {
    var time: Double
    var delta = 0
    var phase = 0
    var momentum = 0
    var wheel = false
}

struct Gesture {
    let name: String
    var viewport = 600.0
    var offset = 0.0
    let inputs: [Input]
}

let rate = 120.0

/// Fingers that travel `distance` in `seconds`, rest for `hold` and lift.
func fingers(at start: Double = 0, _ distance: Int, in seconds: Double, hold: Double = 0) -> [Input]
{
    let count = max(1, Int(seconds * rate))
    var inputs: [Input] = []
    var sent = 0
    for i in 1...count {
        let due = distance * i / count
        inputs.append(
            Input(time: start + Double(i - 1) / rate, delta: due - sent, phase: i == 1 ? 1 : 2))
        sent = due
    }
    inputs.append(Input(time: start + Double(count) / rate + hold, phase: 4))
    return inputs
}

/// Fingers that lift at `speed` points a second, and the glide that follows.
func flick(_ speed: Double, rate retained: Double = 0.998) -> [Input] {
    var inputs = fingers(Int(speed * 0.05), in: 0.05)
    let start = inputs.last!.time
    let decay = -1000 * log(retained)
    var sent = 0
    var i = 1
    while true {
        let t = Double(i) / rate
        let due = Int((speed / decay * (1 - exp(-decay * t))).rounded())
        let ended = abs(speed) * exp(-decay * t) < 20
        inputs.append(
            Input(
                time: start + t, delta: ended ? 0 : due - sent, momentum: ended ? 3 : i == 1 ? 1 : 2
            ))
        if ended { return inputs }
        sent = due
        i += 1
    }
}

let bottom = 40000.0
let gestures = [
    Gesture(name: "pull-600", inputs: fingers(400, in: 0.8, hold: 0.5)),
    Gesture(name: "drag", offset: 6000, inputs: fingers(-400, in: 0.8, hold: 0.3)),
    Gesture(name: "pull-600-far", inputs: fingers(1200, in: 1.2, hold: 0.5)),
    Gesture(name: "pull-300", viewport: 300, inputs: fingers(400, in: 0.8, hold: 0.5)),
    Gesture(name: "pull-end-600", offset: bottom - 600, inputs: fingers(-400, in: 0.8, hold: 0.5)),
    Gesture(name: "release-moving", inputs: fingers(300, in: 0.2)),
    Gesture(name: "edge-1000", offset: 300, inputs: flick(1000)),
    Gesture(name: "edge-3000", offset: 500, inputs: flick(3000)),
    Gesture(name: "edge-6000", offset: 500, inputs: flick(6000)),
    Gesture(name: "edge-300-3000", viewport: 300, offset: 500, inputs: flick(3000)),
    Gesture(name: "glide-3000", offset: 12000, inputs: flick(-3000)),
    // The same release with other glides: the view should move alike.
    Gesture(name: "glide-3000-short", offset: 12000, inputs: flick(-3000, rate: 0.99)),
    Gesture(name: "glide-3000-long", offset: 12000, inputs: flick(-3000, rate: 0.9985)),
    Gesture(name: "glide-500", offset: 12000, inputs: flick(-500)),
    Gesture(name: "glide-1000", offset: 12000, inputs: flick(-1000)),
    Gesture(name: "glide-6000", offset: 12000, inputs: flick(-6000)),
    Gesture(
        name: "catch-return",
        inputs: fingers(400, in: 0.4, hold: 0.2) + fingers(at: 0.75, 200, in: 0.4, hold: 0.4)),
    Gesture(
        name: "catch-back",
        inputs: fingers(400, in: 0.4, hold: 0.2) + fingers(at: 0.75, -200, in: 0.4, hold: 0.4)),
    Gesture(name: "wheel-1", offset: 6000, inputs: [Input(time: 0, delta: -1, wheel: true)]),
    Gesture(
        name: "wheel-5", offset: 6000,
        inputs: (0..<5).map { Input(time: Double($0) * 0.06, delta: -1, wheel: true) }),
    Gesture(name: "wheel-top", offset: 20, inputs: [Input(time: 0, delta: 5, wheel: true)]),
]

final class Rows: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirty: NSRect) {
        NSColor(white: 0.22, alpha: 1).setFill()
        dirty.fill()
        // Past the top, the whole dirty area can lie above the first row.
        guard dirty.maxY > 0 else { return }
        let text: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor(white: 0.36, alpha: 1),
            .font: NSFont.systemFont(ofSize: 13),
        ]
        for row in Int(max(0, dirty.minY) / 40)...Int(dirty.maxY / 40) {
            "Row \(row)".draw(at: NSPoint(x: 20, y: Double(row) * 40 + 10), withAttributes: text)
        }
    }
}

/// Overriding `scrollWheel` keeps the view from following a gesture on its
/// own thread, where it would wait for a real trackpad's events.
final class ScriptedScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) { super.scrollWheel(with: event) }
}

@MainActor
final class Recorder: NSObject, NSApplicationDelegate {
    let directory: String
    let queue: [Gesture]
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
        styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let scroll = ScriptedScrollView()
    var lines: [String] = []
    var index = -1
    var started = 0.0
    var sent = 0
    var link: CADisplayLink?

    init(directory: String, only: String?) {
        self.directory = directory
        queue = gestures.filter { only == nil || $0.name.hasPrefix(only!) }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        window.title = "Scroll recorder"
        window.appearance = NSAppearance(named: .darkAqua)
        scroll.documentView = Rows(frame: NSRect(x: 0, y: 0, width: 640, height: bottom))
        scroll.hasVerticalScroller = true
        scroll.verticalScrollElasticity = .allowed
        window.contentView!.addSubview(scroll)
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        link = scroll.displayLink(target: self, selector: #selector(tick))
        link!.add(to: .main, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in next() }
    }

    @objc func tick(_ link: CADisplayLink) {
        guard index >= 0 else { return }
        let bounds = scroll.contentView.bounds
        let shown = scroll.contentView.layer?.presentation()?.bounds.origin.y ?? bounds.origin.y
        lines.append("frame,\(link.timestamp),\(link.targetTimestamp),\(bounds.origin.y),\(shown)")
    }

    func next() {
        if index >= 0 {
            try! lines.joined(separator: "\n").write(
                toFile: "\(directory)/\(queue[index].name).csv", atomically: true, encoding: .utf8)
        }
        index += 1
        guard index < queue.count else { return NSApp.terminate(nil) }
        let gesture = queue[index]
        window.title = "Scroll recorder: \(gesture.name)"
        scroll.frame = NSRect(x: 0, y: 600 - gesture.viewport, width: 640, height: gesture.viewport)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: gesture.offset))
        scroll.reflectScrolledClipView(scroll.contentView)
        lines = ["setup,\(gesture.viewport),\(bottom),\(gesture.offset)"]
        started = CACurrentMediaTime() + 0.2
        sent = 0
        for input in gesture.inputs {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
            timer.schedule(
                deadline: .now() + 0.2 + input.time, leeway: .nanoseconds(0))
            timer.setEventHandler { [self] in
                timer.cancel()
                MainActor.assumeIsolated { send(input) }
            }
            timer.resume()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2 + gesture.inputs.last!.time + 1.5) {
            [self] in next()
        }
    }

    func send(_ input: Input) {
        let event = CGEvent(
            scrollWheelEvent2Source: nil, units: input.wheel ? .line : .pixel, wheelCount: 1,
            wheel1: Int32(input.delta), wheel2: 0, wheel3: 0)!
        if !input.wheel {
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(input.phase))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(input.momentum))
        }
        event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        lines.append(
            "event,\(CACurrentMediaTime()),\(input.phase),\(input.momentum),\(input.delta),\(input.wheel ? 1 : 0)"
        )
        scroll.scrollWheel(with: NSEvent(cgEvent: event)!)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

MainActor.assumeIsolated {
    let arguments = CommandLine.arguments
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let recorder = Recorder(
        directory: arguments[1], only: arguments.count > 2 ? arguments[2] : nil)
    app.delegate = recorder
    withExtendedLifetime(recorder) { app.run() }
}
