// Window messages, as Windows delivers them, through the host's input state
// to BitmeadowUI events. Each message carries its parameters packed as Win32
// packs them; no window or input device is involved.

import BitmeadowInput
import BitmeadowUI
import Testing
import WinSDK
import WindowsTranslation

@MainActor
struct WindowsInputTests {
    private var state = WindowsInputState()
    /// A message's time, in nanoseconds; each message comes a millisecond
    /// after the last unless a test says otherwise.
    private var time: UInt64 = 1_000_000_000

    /// lParam of a pointer message: client coordinates in pixels, each a
    /// signed 16-bit word.
    private static func point(_ x: Int16, _ y: Int16) -> LPARAM {
        LPARAM(Int(UInt16(bitPattern: x)) | Int(UInt16(bitPattern: y)) << 16)
    }

    /// lParam of a key message: its scan code, the extended flag, and the
    /// flag that says the key was already down.
    private static func key(_ scanCode: UInt32, extended: Bool = false, repeated: Bool = false)
        -> LPARAM
    {
        var value = Int(scanCode) << 16 | 1
        if extended { value |= 1 << 24 }
        if repeated { value |= 1 << 30 }
        return LPARAM(value)
    }

    private mutating func record(
        _ message: Int32, wParam: WPARAM = 0, lParam: LPARAM = 0, scale: Double = 1,
        after nanoseconds: UInt64 = 1_000_000, characters: String? = nil
    ) -> (record: WindowsInputRecord, effect: WindowsInputEffect?)? {
        time += nanoseconds
        return state.record(
            message: UINT(message), wParam: wParam, lParam: lParam, scale: scale, timestamp: time,
            characters: characters)
    }

    @Test("The first move over the window enters it and asks to hear when the pointer leaves")
    mutating func firstMoveEnters() throws {
        let first = try #require(record(WM_MOUSEMOVE, lParam: Self.point(200, 100), scale: 2))
        #expect(first.record.kind == .pointerMoved(entered: true))
        #expect(first.record.location == Point(x: 100, y: 50))
        #expect(first.effect == .trackLeave)
        #expect(
            WindowsInputTranslation.events(first.record).map(\.type) == [
                .pointerEntered, .pointerMoved,
            ])

        let second = try #require(record(WM_MOUSEMOVE, lParam: Self.point(202, 100), scale: 2))
        #expect(second.record.kind == .pointerMoved(entered: false))
        #expect(second.effect == nil)

        let left = try #require(record(WM_MOUSELEAVE))
        #expect(left.record.kind == .pointerExited)
        #expect(left.record.location == Point(x: 101, y: 50))
        let again = try #require(record(WM_MOUSEMOVE, lParam: Self.point(0, 0)))
        #expect(again.record.kind == .pointerMoved(entered: true))
    }

    @Test("A captured pointer left or above the window reports negative points")
    mutating func capturedPointerOutside() throws {
        let moved = try #require(record(WM_MOUSEMOVE, lParam: Self.point(-30, -6), scale: 1.5))
        #expect(moved.record.location == Point(x: -20, y: -4))
    }

    @Test("A move with a button held drags")
    mutating func drag() throws {
        let moved = try #require(
            record(WM_MOUSEMOVE, wParam: WPARAM(MK_LBUTTON), lParam: Self.point(4, 4)))
        #expect(moved.record.buttons == [.left])
        #expect(WindowsInputTranslation.events(moved.record).last?.type == .pointerDragged)
    }

    @Test("A press captures the pointer, and releasing the last button releases it")
    mutating func capture() throws {
        let down = try #require(
            record(WM_LBUTTONDOWN, wParam: WPARAM(MK_LBUTTON), lParam: Self.point(10, 20)))
        #expect(down.record.kind == .pointerDown(.left, clickCount: 1))
        #expect(down.effect == .capture)

        let other = try #require(
            record(
                WM_RBUTTONDOWN, wParam: WPARAM(MK_LBUTTON | MK_RBUTTON), lParam: Self.point(10, 20))
        )
        #expect(other.record.kind == .pointerDown(.right, clickCount: 1))

        let held = try #require(
            record(WM_LBUTTONUP, wParam: WPARAM(MK_RBUTTON), lParam: Self.point(10, 20)))
        #expect(held.record.kind == .pointerUp(.left))
        #expect(held.record.buttons == [.right])
        #expect(held.effect == nil)

        let last = try #require(record(WM_RBUTTONUP, lParam: Self.point(10, 20)))
        #expect(last.effect == .release)
        let events = WindowsInputTranslation.events(last.record)
        #expect(events.map(\.type) == [.pointerUp])
        #expect(events.first?.button == .right)
    }

    @Test("Presses of one button within the double-click time count up")
    mutating func clickCount() throws {
        let interval = UInt64(GetDoubleClickTime()) * 1_000_000
        var counts: [Int] = []
        for delay in [interval, 1_000_000, 1_000_000, interval + 1] {
            let down = try #require(
                record(WM_LBUTTONDOWN, wParam: WPARAM(MK_LBUTTON), after: delay))
            guard case .pointerDown(_, let count) = down.record.kind else {
                Issue.record("\(down.record.kind) is no press")
                return
            }
            counts.append(count)
            _ = record(WM_LBUTTONUP)
        }
        #expect(counts == [1, 2, 3, 1])

        let right = try #require(record(WM_RBUTTONDOWN, wParam: WPARAM(MK_RBUTTON)))
        #expect(right.record.kind == .pointerDown(.right, clickCount: 1))
    }

    @Test("The extra buttons are back and forward")
    mutating func extraButtons() throws {
        let back = try #require(
            record(WM_XBUTTONDOWN, wParam: WPARAM(XBUTTON1) << 16 | WPARAM(MK_XBUTTON1)))
        #expect(back.record.kind == .pointerDown(.back, clickCount: 1))
        #expect(back.record.buttons == [.back])
        let forward = try #require(record(WM_XBUTTONUP, wParam: WPARAM(XBUTTON2) << 16))
        #expect(forward.record.kind == .pointerUp(.forward))
    }

    @Test("A wheel detent away from the user scrolls back, where the pointer is")
    mutating func wheel() throws {
        _ = record(WM_MOUSEMOVE, lParam: Self.point(40, 30))
        // The pointer moved without a move message, as SetCursorPos does.
        let away = try #require(
            record(
                WM_MOUSEWHEEL, wParam: WPARAM(WHEEL_DELTA) << 16, lParam: Self.point(120, 60),
                scale: 2))
        #expect(away.record.kind == .wheel(vertical: 1, horizontal: 0))
        #expect(away.record.location == Point(x: 60, y: 30))
        let scroll = try #require(WindowsInputTranslation.events(away.record).first)
        #expect(scroll.type == .scrollWheel)
        #expect(scroll.scrollDeltaY == -1)
        #expect(scroll.scrollDetentsY == -1)

        let toward = Int16(-2 * Int16(WHEEL_DELTA))
        let back = try #require(
            record(WM_MOUSEWHEEL, wParam: WPARAM(UInt16(bitPattern: toward)) << 16))
        #expect(back.record.kind == .wheel(vertical: -2, horizontal: 0))

        let right = try #require(record(WM_MOUSEHWHEEL, wParam: WPARAM(WHEEL_DELTA / 2) << 16))
        #expect(right.record.kind == .wheel(vertical: 0, horizontal: 0.5))
        #expect(WindowsInputTranslation.events(right.record).first?.scrollDeltaX == 0.5)
    }

    @Test("Keys name their physical key by scan code, with the text they typed")
    mutating func keys() throws {
        let a = try #require(record(WM_KEYDOWN, lParam: Self.key(0x1E), characters: "a"))
        #expect(
            a.record.kind
                == .keyDown(scanCode: 0x1E, extended: false, characters: "a", isRepeat: false))
        let event = try #require(WindowsInputTranslation.events(a.record).first)
        #expect(event.type == .keyDown)
        #expect(event.keyCode == .letterA)
        #expect(event.characters == "a")
        #expect(event.isARepeat == false)

        let held = try #require(
            record(WM_KEYDOWN, lParam: Self.key(0x1E, repeated: true), characters: "a"))
        #expect(WindowsInputTranslation.events(held.record).first?.isARepeat == true)

        let up = try #require(record(WM_KEYUP, lParam: Self.key(0x1E)))
        #expect(WindowsInputTranslation.events(up.record).map(\.type) == [.keyUp])

        let system = try #require(record(WM_SYSKEYDOWN, lParam: Self.key(0x3E)))
        #expect(WindowsInputTranslation.events(system.record).first?.keyCode == .f4)
    }

    @Test("The extended flag separates the navigation keys from the keypad's")
    func extendedKeys() {
        #expect(WindowsInputTranslation.physicalKey(scanCode: 0x48, extended: true) == .upArrow)
        #expect(
            WindowsInputTranslation.physicalKey(scanCode: 0x53, extended: true) == .forwardDelete)
        #expect(WindowsInputTranslation.physicalKey(scanCode: 0x1C, extended: true) == .return)
        #expect(WindowsInputTranslation.physicalKey(scanCode: 0x48, extended: false) == .unknown)
        #expect(WindowsInputTranslation.physicalKey(scanCode: 0x7F, extended: false) == .unknown)
    }

    @Test("A key the input method consumed reaches no client")
    mutating func processKey() {
        // VK_PROCESSKEY, as the Enter that confirms a composition arrives.
        #expect(record(WM_KEYDOWN, wParam: 0xE5, lParam: Self.key(0x1C)) == nil)
    }

    @Test("Messages that carry no input leave the state alone")
    mutating func otherMessages() {
        #expect(record(WM_PAINT) == nil)
        #expect(record(WM_SIZE, lParam: Self.point(800, 600)) == nil)
    }
}
