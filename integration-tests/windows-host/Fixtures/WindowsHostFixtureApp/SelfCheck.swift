// The fixture's checks of the Windows host, each run on itself through the
// same Win32 calls a person's actions reach the window by. A check closes
// the window once it passes, so the run exits 0 only when it passed and the
// application then shut down; a failure exits 1 with its reason.
//
// - `--press-check` clicks the button through the system's input queue and
//   passes when the press arrives.
// - `--presentation-check` requires the window to stay hidden until a frame
//   is drawn, resizes it a step a frame, minimizes it, restores it, and
//   passes when every frame's size matches the client area
//   at the window's scale and nothing rendered while it was minimized.

// - `--retained-check` holds a UI reply, then closes during GPU retirement.
// - `--recovery-check` loses the graphics device twice, and passes when
//   the display accepts new frames after each loss, and after a resize on
//   the replacement.
// - `--gpu-view-check` shows a view the application draws on a device of its
//   own, at rest, and loses the window's device twice. It passes when the view
//   drew once on each device, by itself.
// - `--appearance-check` starts in a prefix whose user chose dark
//   applications and an orange accent, passes when the scene shows both,
//   and when it shows light after the user's choice changes.
// - `--composition-check` focuses the text field, composes text through
//   the input method as typing would, and passes when the field shows the
//   composition as marked text and then holds it once committed.
// - `--accessibility-check` reads the window from another thread as a
//   screen reader does, through UI Automation: it walks the tree to the
//   text field by its control type and to the button by its name, and
//   passes when the button's bounds are where the button shows on screen.
// - `--drop-check` puts text on the clipboard and drags the clipboard's
//   data object onto the fixture's drop zone with OLE, from another thread
//   as another application would, and passes when the zone receives the
//   text with LF line endings.
// - `--scroll-check` turns the wheel two detents toward the user over the
//   scroll view through the system's input queue, and passes when its
//   content moves down two line distances.
// - `--clipboard-check` copies text through the scene's pasteboard and
//   reads it as Windows applications do, then reads what Windows wrote.

import Foundation
import Bitmeadow
import BitmeadowSynchronization
import WinSDK
import WindowsCOM
import WindowsUI

/// Count distinct targets of one immutable revision only during a withheld
/// UI response. The render owner calls this after the display accepts the frame.
enum SubmissionCheck {
    private struct State: Sendable {
        var onRecording: (@MainActor @Sendable () -> Void)?
        var onSubmission: (@MainActor @Sendable () -> Void)?
        var uiThread: DWORD = 0
        var revision: UInt64?
        var last: UInt64 = 0
        var count = 0
    }
    private static let state = Lock(State())

    static func beforeRecording() {
        hold(
            state.withLock { state in
                defer { state.onRecording = nil }
                return state.onRecording
            })
    }

    private static func hold(_ action: (@MainActor @Sendable () -> Void)?) {
        if let action {
            let released = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                action()
                released.signal()
            }
            precondition(released.wait(timeout: .now() + 15) == .success)
        }
    }

    static func record(_ revision: UInt64, _ target: UInt64, _ sampled: Bool) {
        hold(
            state.withLock { state in
                defer { state.onSubmission = nil }
                return state.onSubmission
            })
        state.withLock {
            guard $0.uiThread != 0, sampled else { return }
            precondition(GetCurrentThreadId() != $0.uiThread)
            precondition($0.revision == nil || $0.revision == revision)
            precondition(target > $0.last)
            $0.revision = revision
            $0.last = target
            $0.count += 1
        }
    }

    static func onRecording(_ action: @escaping @MainActor @Sendable () -> Void) {
        state.withLock { $0.onRecording = action }
    }

    static func onSubmission(_ action: @escaping @MainActor @Sendable () -> Void) {
        state.withLock { $0.onSubmission = action }
    }

    @MainActor static func holdFrame() -> UInt64 {
        state.withLock { $0.uiThread = GetCurrentThreadId() }
        // Simulate a modal window operation. Service synchronous Win32
        // messages required by WSI, without returning a new publication.
        var message = unsafe MSG()
        let start = GetTickCount64()
        while state.withLock({ $0.count }) < 3 {
            _ = unsafe PeekMessageW(&message, nil, 0, 0, UINT(PM_NOREMOVE))
            _ = SwitchToThread()
            precondition(GetTickCount64() - start < 15000, "presentation stalled with UI")
        }
        return state.withLock {
            $0.uiThread = 0
            return $0.last
        }
    }
}

/// Loses the device when asked, and counts the frames accepted since.
enum RecoveryCheck {
    private struct State: Sendable {
        var asked = false
        var losses = 0
        var accepted = 0
    }
    private static let state = Lock(State())

    static func lose() { state.withLock { $0.asked = true } }

    /// The render thread asks before each frame; one request loses one
    /// device.
    static func takeLoss() -> Bool {
        state.withLock {
            guard $0.asked else { return false }
            $0.asked = false
            $0.losses += 1
            $0.accepted = 0
            return true
        }
    }

    static func record(_ revision: UInt64, _ target: UInt64, _ sampled: Bool) {
        state.withLock { $0.accepted += 1 }
    }

    /// Frames accepted since loss number `loss`, 0 before it.
    static func accepted(since loss: Int) -> Int {
        state.withLock { $0.losses == loss ? $0.accepted : 0 }
    }
}

@MainActor
final class SelfCheck {
    private enum Kind: String {
        case press = "--press-check"
        case retained = "--retained-check"
        case recovery = "--recovery-check"
        case gpuView = "--gpu-view-check"
        case presentation = "--presentation-check"
        case appearance = "--appearance-check"
        case clipboard = "--clipboard-check"
        case composition = "--composition-check"
        case accessibility = "--accessibility-check"
        case drop = "--drop-check"
        case scroll = "--scroll-check"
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
        case holding
        case resumed(UInt64)
        /// The device was lost, for the numbered time.
        case lost(Int)
        /// Frames follow a change of the user's settings.
        case restyled(until: Int)
        /// A UI Automation client works on another thread.
        case automating
        /// Another thread drags the clipboard onto the window.
        case dragging
        /// Frames follow wheel input.
        case scrolled(until: Int)
        /// Frames follow a composition, then its commit.
        case composed(until: Int)
        case committed(until: Int)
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

    private static var outstanding = false
    static func verifyExit() {
        if outstanding { fail("host exited before completing its check") }
    }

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
        Self.outstanding = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds) {
            Self.fail("\(kind.rawValue) did not finish within \(Int(Self.seconds)) seconds")
        }
    }

    func dropped(_ text: String) {
        guard kind == .drop else { return }
        guard text == "dropped from windows\nline two" else {
            Self.fail("the drop zone received \(String(reflecting: text))")
        }
        finish()
    }

    func buttonPressed(field: TextField) {
        switch kind {
        case .press: finish()
        default: break
        }
    }

    func frameArrived(
        marker: View, time: FrameTime, size: Size, scale: Double, button: Rect, field: TextField,
        dropZone: Rect, scrollView: ScrollView, gpuCheck: GPUViewCheck?
    ) {
        frames += 1
        switch (kind, step) {
        case (.retained, .settling) where frames == Self.settlingFrames:
            marker.animate(.opacity, from: 0.6, to: 1, timing: AnimationTiming(duration: 30))
            step = .holding
        case (.retained, .holding):
            step = .resumed(SubmissionCheck.holdFrame())
        case (.retained, .resumed(let last)):
            guard time.targetPresentationNanoseconds >= last else {
                Self.fail("a stale target survived the UI stall")
            }
            step = .finished
            SubmissionCheck.onRecording {
                let handle = unsafe Self.window
                var before = RECT()
                var after = RECT()
                _ = unsafe GetClientRect(handle, &before)
                self.grow(by: Self.resizeStep)
                _ = unsafe GetClientRect(handle, &after)
                guard after.right > before.right else {
                    Self.fail("resize stalled during recording")
                }
                SubmissionCheck.onSubmission {
                    let window = unsafe Self.window
                    _ = unsafe SendMessageW(window, UINT(WM_CLOSE), 0, 0)
                    _ = unsafe SendMessageW(window, UINT(WM_CLOSE), 0, 0)
                    guard unsafe IsWindow(window) else {
                        Self.fail("destroyed HWND before retirement")
                    }
                    Self.outstanding = false
                    report("--retained-check: passed")
                }
            }
        case (.gpuView, .settling) where gpuCheck?.hasRested(after: 1) == true:
            RecoveryCheck.lose()
            step = .lost(1)
        case (.gpuView, .lost(let loss))
        where RecoveryCheck.accepted(since: loss) >= Self.settlingFrames
            && gpuCheck?.hasRested(after: loss + 1) == true:
            if loss == 1 {
                RecoveryCheck.lose()
                step = .lost(2)
            } else {
                finish()
            }
        case (.recovery, .settling) where frames == Self.settlingFrames:
            RecoveryCheck.lose()
            step = .lost(1)
        case (.recovery, .lost(let loss))
        where RecoveryCheck.accepted(since: loss) >= Self.settlingFrames:
            if loss == 1 {
                grow(by: Self.resizeStep)
                RecoveryCheck.lose()
                step = .lost(2)
            } else {
                finish()
            }
        case (.appearance, .settling) where frames == Self.settlingFrames:
            // The lane's prefix holds Settings' orange, #FF8C00.
            let orange = Color(r: 1, g: 140 / 255, b: 0, a: 1)
            guard marker.effectiveAppearance == .dark, marker.effectivePalette.primary == orange
            else {
                Self.fail(
                    "the scene shows \(marker.effectiveAppearance) with accent "
                        + "\(marker.effectivePalette.primary), the user chose dark and orange")
            }
            Self.setUserSetting(
                #"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"#,
                "AppsUseLightTheme", 1)
            // Windows tells every top-level window that a setting changed.
            _ = "ImmersiveColorSet".withCString(encodedAs: UTF16.self) { area in
                unsafe SendMessageW(
                    Self.window, UINT(WM_SETTINGCHANGE), 0, LPARAM(Int(bitPattern: area)))
            }
            step = .restyled(until: frames + Self.followingFrames)
        case (.appearance, .restyled(let until)) where frames >= until:
            guard marker.effectiveAppearance == .light else {
                Self.fail(
                    "the scene stayed \(marker.effectiveAppearance) after the user chose light")
            }
            finish()
        case (.clipboard, .settling) where frames == Self.settlingFrames:
            step = .finished
            let pasteboard = marker.uiContext.services.pasteboard
            Task { @MainActor in
                do {
                    let written = "héllo\nwörld 🙂"
                    try await pasteboard.writeString(written)
                    guard let windows = Self.clipboardText(), windows == "héllo\r\nwörld 🙂" else {
                        Self.fail(
                            "Windows reads \(String(reflecting: Self.clipboardText())) after copying \(String(reflecting: written))"
                        )
                    }
                    Self.setClipboardText("from windows\r\nline two")
                    let read = try await pasteboard.readString()
                    guard read == "from windows\nline two" else {
                        Self.fail(
                            "the pasteboard reads \(String(reflecting: read)) of what Windows copied"
                        )
                    }
                    self.finish()
                } catch {
                    Self.fail("the pasteboard failed: \(error)")
                }
            }
        case (.composition, .settling) where frames == Self.settlingFrames:
            _ = unsafe SetForegroundWindow(Self.window)
            _ = unsafe SetFocus(Self.window)
            guard field.window?.makeFirstResponder(field) == true else {
                Self.fail("the text field took no focus")
            }
            Self.composition(set: Self.composed)
            step = .composed(until: frames + Self.followingFrames)
        case (.composition, .composed(let until)) where frames >= until:
            guard field.hasMarkedText, field.markedRange == 0..<Self.composed.utf16.count,
                field.stringValue == Self.composed
            else {
                Self.fail(
                    "the field holds \(String(reflecting: field.stringValue)), marked "
                        + "\(String(describing: field.markedRange)), while composing \(Self.composed)"
                )
            }
            Self.composition(set: nil)
            step = .committed(until: frames + Self.followingFrames)
        case (.composition, .committed(let until)) where frames >= until:
            guard !field.hasMarkedText, field.stringValue == Self.composed else {
                Self.fail(
                    "the field holds \(String(reflecting: field.stringValue)) after committing "
                        + "\(Self.composed), marked: \(field.hasMarkedText)")
            }
            finish()
        case (.scroll, .settling) where frames == Self.settlingFrames:
            guard scrollView.contentOffset.y == 0 else {
                Self.fail("the scroll view starts at \(scrollView.contentOffset.y)")
            }
            wheel(over: scrollView.frame, scale: scale, detents: -2)
            step = .scrolled(until: frames + Self.followingFrames)
        case (.scroll, .scrolled(let until)) where frames >= until:
            let expected = 2 * scrollView.lineScrollDistance
            guard abs(scrollView.contentOffset.y - expected) < 0.5, scrollView.contentOffset.x == 0
            else {
                Self.fail(
                    "the scroll view moved to \(scrollView.contentOffset) after two detents, not y \(expected)"
                )
            }
            finish()
        case (.drop, .settling) where frames == Self.settlingFrames:
            Self.setClipboardText("dropped from windows\r\nline two")
            let window = unsafe Self.window
            var target = POINT(
                x: Int32(((dropZone.x + dropZone.width / 2) * scale).rounded()),
                y: Int32(((dropZone.y + dropZone.height / 2) * scale).rounded()))
            _ = unsafe ClientToScreen(window, &target)
            _ = SetCursorPos(target.x, target.y)
            Thread.detachNewThread { Self.dragClipboard() }
            step = .dragging
        case (.accessibility, .settling) where frames == Self.settlingFrames:
            let window = unsafe Self.window
            var origin = POINT(x: 0, y: 0)
            _ = unsafe ClientToScreen(window, &origin)
            let expected = RECT(
                left: origin.x + Int32((button.x * scale).rounded()),
                top: origin.y + Int32((button.y * scale).rounded()),
                right: origin.x + Int32(((button.x + button.width) * scale).rounded()),
                bottom: origin.y + Int32(((button.y + button.height) * scale).rounded()))
            let address = Int(bitPattern: window)
            Thread.detachNewThread {
                Self.automate(address, button: expected)
                Task { @MainActor in self.finish() }
            }
            step = .automating
        case (.press, .settling) where frames == Self.settlingFrames:
            click(button, scale: scale)
            step = .finished
        case (.presentation, .settling) where frames == 1:
            // Nothing is drawn yet, so nothing may show.
            guard unsafe !IsWindowVisible(Self.window) else {
                Self.fail("the window showed before its first frame")
            }
        case (.presentation, .settling) where frames == Self.settlingFrames:
            guard unsafe IsWindowVisible(Self.window) else {
                Self.fail("the window stayed hidden after its first frames")
            }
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
        Self.outstanding = false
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

    /// Turn the wheel `detents` over the centre of `frame`, in the window's
    /// points, through the system's input queue; positive is away from the
    /// user.
    private func wheel(over frame: Rect, scale: Double, detents: Int32) {
        var point = POINT(
            x: LONG((frame.x + frame.width / 2) * scale),
            y: LONG((frame.y + frame.height / 2) * scale))
        _ = unsafe ClientToScreen(Self.window, &point)
        _ = unsafe SetForegroundWindow(Self.window)
        _ = SetCursorPos(point.x, point.y)
        var input = INPUT()
        input.type = DWORD(INPUT_MOUSE)
        input.mi.dwFlags = DWORD(MOUSEEVENTF_WHEEL)
        input.mi.mouseData = DWORD(bitPattern: detents * WHEEL_DELTA)
        let sent = unsafe SendInput(1, &input, Int32(MemoryLayout<INPUT>.size))
        guard sent == 1 else { Self.fail("SendInput failed: \(GetLastError())") }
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

    /// Find the text field and the button as a UI Automation client in
    /// another process would, from a thread of its own, and require the
    /// button's bounds where it shows. Wine's client wraps no control
    /// pattern, so the check performs no action.
    private nonisolated static func automate(_ windowAddress: Int, button expected: RECT) {
        guard CoInitializeEx(nil, DWORD(COINIT_MULTITHREADED.rawValue)) >= 0 else {
            fail("COM did not start")
        }
        var created: UnsafeMutableRawPointer?
        guard
            unsafe CoCreateInstance(
                CLSID_CUIAutomation, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue),
                UIA.Automation.iid, &created) >= 0,
            let created = unsafe created
        else { fail("UI Automation is unavailable") }
        let automation = unsafe UIA.Automation(owning: created)
        guard
            let root = try? unsafe automation.elementFromHandle(
                hwnd: UnsafeMutableRawPointer(bitPattern: windowAddress)) ?? nil
        else { fail("UI Automation found no element for the window") }

        // A walker over every element. Wine evaluates property conditions
        // only for Boolean and integer-array properties, so the check
        // matches elements itself.
        let walker: UIA.AutomationTreeWalker
        do {
            guard let everything = try automation.createTrueCondition(),
                let made = try automation.createTreeWalker(condition: everything)
            else { fail("UI Automation made no tree walker") }
            walker = made
        } catch {
            fail("the tree walker failed: \(error)")
        }

        /// The first element below `parent`, depth first, that `matches`.
        func find(
            below parent: borrowing UIA.AutomationElement,
            _ matches: (borrowing UIA.AutomationElement) -> Bool
        ) -> UIA.AutomationElement? {
            var child = (try? walker.getFirstChildElement(element: parent)) ?? nil
            while let current = child.take() {
                if matches(current) { return current }
                if let found = find(below: current, matches) { return found }
                child = (try? walker.getNextSiblingElement(element: current)) ?? nil
            }
            return nil
        }

        func controlType(_ element: borrowing UIA.AutomationElement) -> Int32 {
            var type = Int32(0)
            _ = try? unsafe element.get_CurrentControlType(retVal: &type)
            return type
        }

        func name(_ element: borrowing UIA.AutomationElement) -> String {
            var name: BSTR?
            guard (try? unsafe element.get_CurrentName(retVal: &name)) != nil,
                let name = unsafe name
            else { return "" }
            defer { unsafe SysFreeString(name) }
            return unsafe String(decodingCString: name, as: UTF16.self)
        }

        guard find(below: root, { controlType($0) == 50004 }) != nil else {
            fail("UI Automation found no edit control below the window")
        }
        guard let button = find(below: root, { name($0) == "Press" }) else {
            fail("UI Automation found no element named Press below the window")
        }
        var bounds = RECT()
        let measured: String
        do {
            try unsafe button.get_CurrentBoundingRectangle(retVal: &bounds)
            measured = "measured"
        } catch {
            measured = "\(error)"
        }
        guard measured == "measured",
            Swift.abs(bounds.left - expected.left) <= 1, Swift.abs(bounds.top - expected.top) <= 1,
            Swift.abs(bounds.right - expected.right) <= 1,
            Swift.abs(bounds.bottom - expected.bottom) <= 1
        else {
            fail(
                "the button's bounds are \(bounds.left),\(bounds.top),\(bounds.right),\(bounds.bottom)"
                    + " where it shows at \(expected.left),\(expected.top),\(expected.right),\(expected.bottom)"
                    + ": \(measured)")
        }
    }

    /// Drag the clipboard's data object to wherever the cursor is, with OLE,
    /// as another application's thread would. The drop source drops after
    /// OLE has polled it a few times.
    private nonisolated static func dragClipboard() {
        guard OleInitialize(nil) >= 0 else { fail("OLE did not start on the dragging thread") }
        var clipboard: UnsafeMutablePointer<IDataObject>?
        guard unsafe OleGetClipboard(&clipboard) >= 0, let clipboard = unsafe clipboard else {
            fail("the clipboard offers no data object")
        }
        let data = unsafe COM.DataObject(owning: UnsafeMutableRawPointer(clipboard))
        let source = unsafe DropSource().interface(OLE.dropSourceTable)
            .assumingMemoryBound(to: IDropSource.self)
        defer { _ = unsafe ComIdentity.release(source) }
        var effect = DWORD(0)
        // `data` holds the clipboard's reference until the drag ends.
        let result = unsafe DoDragDrop(clipboard, source, DWORD(DROPEFFECT_COPY), &effect)
        _ = consume data
        guard result == DRAGDROP_S_DROP, effect == DWORD(DROPEFFECT_COPY) else {
            fail(
                "the drag ended with \(String(UInt32(bitPattern: result), radix: 16)), effect \(effect)"
            )
        }
    }

    /// Text the composition check composes.
    private static let composed = "かな"

    /// Compose `text` through the window's input method, as typing it with
    /// an input method does; nil commits the composition.
    private static func composition(set text: String?) {
        guard let context = unsafe ImmGetContext(window) else {
            fail("the window has no input context")
        }
        defer { _ = unsafe ImmReleaseContext(window, context) }
        guard let text else {
            guard unsafe ImmNotifyIME(context, DWORD(NI_COMPOSITIONSTR), DWORD(CPS_COMPLETE), 0)
            else { fail("the input method committed nothing") }
            return
        }
        var units = Array(text.utf16)
        guard
            unsafe ImmSetCompositionStringW(
                context, DWORD(SCS_SETSTR), &units, DWORD(units.count * 2), nil, 0)
        else { fail("the input method composed nothing") }
    }

    /// The clipboard's text, as another Windows application reads it.
    private static func clipboardText() -> String? {
        guard OpenClipboard(nil) else { return nil }
        defer { _ = CloseClipboard() }
        // CF_UNICODETEXT.
        guard let data = unsafe GetClipboardData(13), let locked = unsafe GlobalLock(data) else {
            return nil
        }
        defer { _ = unsafe GlobalUnlock(data) }
        return unsafe String(
            decodingCString: locked.assumingMemoryBound(to: UInt16.self), as: UTF16.self)
    }

    /// Copy `text` as another Windows application copies it.
    private static func setClipboardText(_ text: String) {
        let units = Array(text.utf16) + [0]
        let bytes = units.count * 2
        guard let data = unsafe GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(bytes)),
            let locked = unsafe GlobalLock(data)
        else { fail("cannot allocate the clipboard's text") }
        units.withUnsafeBytes { unsafe locked.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        _ = unsafe GlobalUnlock(data)
        guard OpenClipboard(nil) else { fail("cannot open the clipboard") }
        defer { _ = CloseClipboard() }
        guard EmptyClipboard(), unsafe SetClipboardData(13, data) != nil else {
            fail("cannot copy: \(GetLastError())")
        }
    }

    /// Set a DWORD of the user's registry, as Settings does.
    private static func setUserSetting(_ key: String, _ name: String, _ value: DWORD) {
        var value = value
        let status = key.withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) { name in
                // HKEY_CURRENT_USER.
                unsafe RegSetKeyValueW(
                    HKEY(bitPattern: 0x8000_0001), key, name, DWORD(REG_DWORD), &value,
                    DWORD(MemoryLayout<DWORD>.size))
            }
        }
        guard status == ERROR_SUCCESS else { fail("cannot set \(name): \(status)") }
    }

    /// The fixture's one window.
    static var window: HWND {
        let found = windowTitle.withCString(encodedAs: UTF16.self) { unsafe FindWindowW(nil, $0) }
        guard let found = unsafe found else { fail("the fixture has no window") }
        return unsafe found
    }

    private nonisolated static func fail(_ reason: String) -> Never {
        FileHandle.standardError.write(Data("self-check failed: \(reason)\n".utf8))
        exit(1)
    }
}

/// An `IDropSource` that drops once OLE has asked it a few times. Only
/// the dragging thread calls it.
nonisolated private final class DropSource: OLE.DropSourceImplementation {
    let com = ComIdentity([OLE.dropSourceTable])
    private var polls = 0

    init() { com.bind(self) }

    func queryContinueDrag(fEscapePressed: Bool, grfKeyState: UInt32) -> HRESULT {
        guard !fEscapePressed else { return DRAGDROP_S_CANCEL }
        polls += 1
        return polls < 6 ? S_OK : DRAGDROP_S_DROP
    }

    func giveFeedback(dwEffect: UInt32) -> HRESULT { DRAGDROP_S_USEDEFAULTCURSORS }
}
