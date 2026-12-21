// An ordinary `@main` application that the Windows host gate starts under
// Proton. It reports, once per line on standard output, what a real
// application can observe of its presentation: the frames it was asked to
// draw, its window's size, the scale its window renders at, whether its
// main-actor code runs on the main thread, and the presses its button
// receives. Its marker moves back and forth a pixel a frame, nearly the
// background's brightness, so nothing flashes on a display someone watches.
//
// With `--press-check` it checks its own input path: once its layout has
// settled it clicks its button through the system's input queue, and closes
// its window when the press arrives. The run exits 0 only when that press
// reached the button and the application then shut down.

import Foundation
import Nucleus
import WinSDK

private let windowTitle = "Nucleus on Windows"

@main
struct WindowsHostFixtureApp: App {
    var body: some Scene {
        WindowGroup(windowTitle) {
            FixtureRootView()
        }
    }
}

@MainActor
final class FixtureRootView: View {
    private let marker = View()
    private let title = Label(windowTitle)
    private let button = Button(title: "Press")
    private var frames = 0
    private var presses = 0

    override init() {
        super.init()
        backgroundColor = Color(0.12, 0.14, 0.18, 1)
        marker.backgroundColor = Color(0.22, 0.26, 0.34, 1)
        title.textColor = Color(0.9, 0.92, 0.95, 1)
        title.fontSize = 28
        button.onPress { [weak self] _ in
            guard let self else { return }
            presses += 1
            report("press \(presses)")
            if PressCheck.enabled { PressCheck.close() }
        }
        addSubview(marker)
        addSubview(title)
        addSubview(button)
        requestFrames { [weak self] time in
            self?.frameDidArrive(at: time)
        }
    }

    override func layout() {
        super.layout()
        // Back and forth a pixel a frame, so the marker never jumps.
        let phase = frames % 128
        let offset = phase < 64 ? phase : 128 - phase
        marker.frame = Rect(x: 16 + Double(offset), y: 96, width: 64, height: 64)
        title.frame = Rect(x: 16, y: 16, width: max(0, bounds.size.width - 32), height: 40)
        button.frame = Rect(x: 16, y: 176, width: 120, height: 36)
    }

    private func frameDidArrive(at time: FrameTime) {
        frames += 1
        // Moving content keeps frames coming, as an animating app would.
        setNeedsLayout()
        let size = bounds.size
        let scale = window?.surfaceAssociation?.transform.backingScaleFactor.value ?? 0
        let thread = Thread.isMainThread ? "main" : "worker"
        report(
            "frame \(frames) size \(Int(size.width))x\(Int(size.height)) scale \(scale) thread \(thread)"
        )
        guard PressCheck.enabled else { return }
        if frames == PressCheck.pressFrame {
            PressCheck.click(at: button.frame, scale: Double(scale))
        } else if frames == PressCheck.lastFrame {
            report("press-check: no press reached the button")
            exit(1)
        }
    }

    private func report(_ line: String) {
        // Unbuffered, so the harness reads each line as it happens.
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

/// The fixture's check of its own input path: a click the system delivers
/// as it delivers a person's.
@MainActor
private enum PressCheck {
    static let enabled = CommandLine.arguments.contains("--press-check")
    /// Frames to wait for the first layouts to settle before clicking.
    static let pressFrame = 30
    /// Frames to wait for the press before failing the run.
    static let lastFrame = 600

    static var window: HWND? {
        windowTitle.withCString(encodedAs: UTF16.self) { unsafe FindWindowW(nil, $0) }
    }

    /// Click the centre of `frame`, in the window's points, through the
    /// system's input queue.
    static func click(at frame: Rect, scale: Double) {
        guard let window = unsafe window else {
            FileHandle.standardError.write(Data("press-check: no window\n".utf8))
            exit(1)
        }
        var point = POINT(
            x: LONG((frame.x + frame.width / 2) * scale),
            y: LONG((frame.y + frame.height / 2) * scale))
        _ = unsafe ClientToScreen(window, &point)
        _ = unsafe SetForegroundWindow(window)
        _ = SetCursorPos(point.x, point.y)
        var inputs = [INPUT(), INPUT()]
        for (index, flags) in [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP].enumerated() {
            inputs[index].type = DWORD(INPUT_MOUSE)
            inputs[index].mi.dwFlags = DWORD(flags)
        }
        let sent = unsafe SendInput(UINT(inputs.count), &inputs, Int32(MemoryLayout<INPUT>.size))
        guard sent == inputs.count else {
            FileHandle.standardError.write(Data("press-check: SendInput failed\n".utf8))
            exit(1)
        }
    }

    /// Close the window as its close button does; the application ends
    /// when its last window closes.
    static func close() {
        guard let window = unsafe window else { return }
        _ = unsafe PostMessageW(window, UINT(WM_CLOSE), 0, 0)
    }
}
