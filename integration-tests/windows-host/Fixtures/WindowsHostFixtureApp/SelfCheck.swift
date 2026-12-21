// The fixture's checks of the Windows host, each run on itself through the
// same Win32 calls a person's actions reach the window by. A check closes
// the window once it passes, so the run exits 0 only when it passed and the
// application then shut down; a failure exits 1 with its reason.
//
// - `--press-check` clicks the button through the system's input queue and
//   passes when the press arrives.
// - `--presentation-check` resizes the window a step a frame, minimizes it,
//   restores it, and passes when every frame's size matches the client area
//   at the window's scale and nothing rendered while it was minimized.

import Foundation
import Nucleus
import WinSDK

@MainActor
final class SelfCheck {
    private enum Kind: String {
        case press = "--press-check"
        case presentation = "--presentation-check"
    }

    private enum Step {
        /// The first layouts settle.
        case settling
        /// The window grows a step a frame.
        case resizing(remaining: Int)
        /// Frames follow the last step before the size is checked.
        case resized(until: Int)
        case minimized
        /// Frames follow the restore before the size is checked.
        case restored(until: Int)
        case finished
    }

    /// Frames to wait for the first layouts to settle.
    private static let settlingFrames = 30
    /// Steps of the live resize, and pixels each adds to both dimensions.
    private static let resizeSteps = 12
    private static let resizeStep: Int32 = 16
    /// Frames to wait after a change before reading its result.
    private static let followingFrames = 10
    /// How long the window stays minimized, and the frames it may render
    /// meanwhile: the ones already under way when it minimized.
    private static let minimizedSeconds = 1.0
    private static let minimizedFrames = 2
    /// The whole check's bound.
    private static let seconds = 60.0

    private let kind: Kind
    private var step = Step.settling
    private var frames = 0
    private var framesWhileMinimized = 0
    private var sizeBeforeMinimizing = Size(width: 0, height: 0)

    /// The check the process's arguments name, if any.
    static func requested() -> SelfCheck? {
        CommandLine.arguments.lazy.compactMap(Kind.init(rawValue:)).first.map(SelfCheck.init)
    }

    private init(kind: Kind) {
        self.kind = kind
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds) {
            Self.fail("\(kind.rawValue) did not finish within \(Int(Self.seconds)) seconds")
        }
    }

    func buttonPressed() {
        if kind == .press { finish() }
    }

    func frameArrived(size: Size, scale: Double, button: Rect) {
        frames += 1
        switch (kind, step) {
        case (.press, .settling) where frames == Self.settlingFrames:
            click(button, scale: scale)
            step = .finished
        case (.presentation, .settling) where frames == Self.settlingFrames:
            step = .resizing(remaining: Self.resizeSteps)
        case (.presentation, .resizing(let remaining)):
            grow(by: Self.resizeStep)
            step =
                remaining > 1
                ? .resizing(remaining: remaining - 1)
                : .resized(until: frames + Self.followingFrames)
        case (.presentation, .resized(let until)) where frames >= until:
            expectClientArea(size: size, scale: scale, after: "resizing")
            sizeBeforeMinimizing = size
            _ = unsafe ShowWindow(Self.window, SW_MINIMIZE)
            step = .minimized
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.minimizedSeconds) {
                self.restore()
            }
        case (.presentation, .minimized):
            framesWhileMinimized += 1
        case (.presentation, .restored(let until)) where frames >= until:
            expectClientArea(size: size, scale: scale, after: "restoring")
            guard size == sizeBeforeMinimizing else {
                Self.fail("restored at \(size), minimized at \(sizeBeforeMinimizing)")
            }
            finish()
        default:
            break
        }
    }

    private func restore() {
        guard unsafe IsIconic(Self.window) else { Self.fail("the window did not minimize") }
        guard framesWhileMinimized <= Self.minimizedFrames else {
            Self.fail("rendered \(framesWhileMinimized) frames while minimized")
        }
        _ = unsafe ShowWindow(Self.window, SW_RESTORE)
        step = .restored(until: frames + Self.followingFrames)
    }

    private func finish() {
        step = .finished
        report("\(kind.rawValue): passed")
        // Close the window as its close button does; the application ends
        // when its last window closes.
        _ = unsafe PostMessageW(Self.window, UINT(WM_CLOSE), 0, 0)
    }

    /// The frame's size in points is the window's client area at the
    /// window's own scale.
    private func expectClientArea(size: Size, scale: Double, after action: String) {
        var client = RECT()
        _ = unsafe GetClientRect(Self.window, &client)
        let dpiScale = Double(unsafe GetDpiForWindow(Self.window)) / 96
        guard scale == dpiScale else {
            Self.fail(
                "after \(action) the window renders at scale \(scale), its DPI is \(dpiScale)")
        }
        let width = Double(client.right - client.left) / scale
        let height = Double(client.bottom - client.top) / scale
        guard abs(size.width - width) < 1, abs(size.height - height) < 1 else {
            Self.fail("after \(action) the frame is \(size), the client area \(width)x\(height)")
        }
    }

    /// Grow the window's outer rectangle by `pixels` in each dimension.
    private func grow(by pixels: Int32) {
        var frame = RECT()
        _ = unsafe GetWindowRect(Self.window, &frame)
        _ = unsafe SetWindowPos(
            Self.window, nil, 0, 0, frame.right - frame.left + pixels,
            frame.bottom - frame.top + pixels,
            UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE))
    }

    /// Click the centre of `frame`, in the window's points, through the
    /// system's input queue.
    private func click(_ frame: Rect, scale: Double) {
        var point = POINT(
            x: LONG((frame.x + frame.width / 2) * scale),
            y: LONG((frame.y + frame.height / 2) * scale))
        _ = unsafe ClientToScreen(Self.window, &point)
        _ = unsafe SetForegroundWindow(Self.window)
        _ = SetCursorPos(point.x, point.y)
        var inputs = [INPUT(), INPUT()]
        for (index, flags) in [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP].enumerated() {
            inputs[index].type = DWORD(INPUT_MOUSE)
            inputs[index].mi.dwFlags = DWORD(flags)
        }
        let sent = unsafe SendInput(UINT(inputs.count), &inputs, Int32(MemoryLayout<INPUT>.size))
        guard sent == inputs.count else { Self.fail("SendInput failed: \(GetLastError())") }
    }

    /// The fixture's one window.
    private static var window: HWND {
        let found = windowTitle.withCString(encodedAs: UTF16.self) { unsafe FindWindowW(nil, $0) }
        guard let found = unsafe found else { fail("the fixture has no window") }
        return unsafe found
    }

    private static func fail(_ reason: String) -> Never {
        FileHandle.standardError.write(Data("self-check failed: \(reason)\n".utf8))
        exit(1)
    }
}
