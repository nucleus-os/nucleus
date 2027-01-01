// Win32 input to BitmeadowUI events. `WindowsInputState.record` reads one
// window message, with the pointer and keyboard state it needs, into a
// record: the only step that touches Windows. Translation is a pure function
// over the record.

#if os(Windows)
package import BitmeadowInput
package import BitmeadowUI
package import WinSDK

/// What one window message says about input.
package struct WindowsInputRecord: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        case pointerDown(PointerButton, clickCount: Int)
        case pointerUp(PointerButton)
        case pointerMoved(entered: Bool)
        case pointerExited
        /// Wheel detents, positive away from the user and to the right.
        case wheel(vertical: Double, horizontal: Double)
        case keyDown(scanCode: UInt32, extended: Bool, characters: String?, isRepeat: Bool)
        case keyUp(scanCode: UInt32, extended: Bool)
    }

    package var kind: Kind
    /// In the window's logical points, from its client area's top left.
    package var location: Point
    package var timestampNanoseconds: UInt64
    package var modifiers: EventModifierFlags
    /// The buttons held after the message.
    package var buttons: PointerButtonMask

    package init(
        kind: Kind, location: Point, timestampNanoseconds: UInt64, modifiers: EventModifierFlags,
        buttons: PointerButtonMask
    ) {
        self.kind = kind
        self.location = location
        self.timestampNanoseconds = timestampNanoseconds
        self.modifiers = modifiers
        self.buttons = buttons
    }
}

/// What reading a message asks of the window afterwards. Each call sends
/// the window messages of its own, so none runs while the state mutates.
package enum WindowsInputEffect: Sendable, Equatable {
    /// Ask for the message that says the pointer left.
    case trackLeave
    /// Keep the pointer's messages while a button is held.
    case capture
    case release
}

/// The pointer state a window's messages leave behind.
package struct WindowsInputState {
    private var hovering = false
    private var location = Point(x: 0, y: 0)
    private var lastClick: (button: PointerButton, time: UInt64, count: Int)?

    package init() {}

    /// Read one message into a record and what it asks of the window.
    /// `characters` is the text a key-down message typed.
    @MainActor
    package mutating func record(
        message: UINT, wParam: WPARAM, lParam: LPARAM, scale: Double, timestamp: UInt64,
        characters: String?
    ) -> (record: WindowsInputRecord, effect: WindowsInputEffect?)? {
        let modifiers = Self.modifiers()
        let buttons = Self.buttons(wParam)
        func pointer() -> Point {
            let x = Int16(truncatingIfNeeded: lParam & 0xFFFF)
            let y = Int16(truncatingIfNeeded: (lParam >> 16) & 0xFFFF)
            return Point(x: Double(x) / scale, y: Double(y) / scale)
        }
        func make(
            _ kind: WindowsInputRecord.Kind, at point: Point, _ effect: WindowsInputEffect? = nil
        ) -> (record: WindowsInputRecord, effect: WindowsInputEffect?) {
            let record = WindowsInputRecord(
                kind: kind, location: point, timestampNanoseconds: timestamp,
                modifiers: modifiers, buttons: buttons)
            return (record, effect)
        }
        switch Int32(message) {
        case WM_MOUSEMOVE:
            location = pointer()
            let entered = !hovering
            hovering = true
            return make(.pointerMoved(entered: entered), at: location, entered ? .trackLeave : nil)
        case WM_MOUSELEAVE:
            hovering = false
            return make(.pointerExited, at: location)
        case WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN, WM_XBUTTONDOWN:
            location = pointer()
            let button = Self.button(message, wParam)
            return make(
                .pointerDown(button, clickCount: click(button, at: timestamp)), at: location,
                .capture)
        case WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP, WM_XBUTTONUP:
            location = pointer()
            return make(
                .pointerUp(Self.button(message, wParam)), at: location,
                buttons.isEmpty ? .release : nil)
        case WM_MOUSEWHEEL, WM_MOUSEHWHEEL:
            // Wheel messages carry the pointer in screen coordinates, which
            // the host converts to the client area's before this reads them.
            location = pointer()
            let delta =
                Double(Int16(truncatingIfNeeded: (wParam >> 16) & 0xFFFF)) / Double(WHEEL_DELTA)
            let vertical = Int32(message) == WM_MOUSEWHEEL
            return make(
                .wheel(vertical: vertical ? delta : 0, horizontal: vertical ? 0 : delta),
                at: location)
        case WM_KEYDOWN, WM_SYSKEYDOWN:
            // VK_PROCESSKEY: the input method consumed the key, as the Enter
            // that confirms a composition, which must not also reach the
            // client.
            if wParam == 0xE5 { return nil }
            let (scanCode, extended) = Self.scanCode(lParam)
            return make(
                .keyDown(
                    scanCode: scanCode, extended: extended,
                    characters: characters,
                    isRepeat: lParam & (1 << 30) != 0),
                at: location)
        case WM_KEYUP, WM_SYSKEYUP:
            let (scanCode, extended) = Self.scanCode(lParam)
            return make(.keyUp(scanCode: scanCode, extended: extended), at: location)
        default:
            return nil
        }
    }

    /// The click count of a press: one more than the last press's when it
    /// was the same button within the system's double-click time.
    private mutating func click(_ button: PointerButton, at time: UInt64) -> Int {
        let interval = UInt64(GetDoubleClickTime()) * 1_000_000
        let count =
            if let last = lastClick, last.button == button, time &- last.time <= interval {
                last.count + 1
            } else {
                1
            }
        lastClick = (button, time, count)
        return count
    }

    private static func button(_ message: UINT, _ wParam: WPARAM) -> PointerButton {
        switch Int32(message) {
        case WM_LBUTTONDOWN, WM_LBUTTONUP: .left
        case WM_RBUTTONDOWN, WM_RBUTTONUP: .right
        case WM_MBUTTONDOWN, WM_MBUTTONUP: .middle
        default: ((wParam >> 16) & 0xFFFF) == WPARAM(XBUTTON1) ? .back : .forward
        }
    }

    private static func buttons(_ wParam: WPARAM) -> PointerButtonMask {
        var buttons: PointerButtonMask = []
        let held = Int32(truncatingIfNeeded: wParam & 0xFFFF)
        if held & MK_LBUTTON != 0 { buttons.insert(.left) }
        if held & MK_RBUTTON != 0 { buttons.insert(.right) }
        if held & MK_MBUTTON != 0 { buttons.insert(.middle) }
        if held & MK_XBUTTON1 != 0 { buttons.insert(.back) }
        if held & MK_XBUTTON2 != 0 { buttons.insert(.forward) }
        return buttons
    }

    package static func modifiers() -> EventModifierFlags {
        func held(_ key: Int32) -> Bool { GetKeyState(key) < 0 }
        var flags: EventModifierFlags = []
        if held(VK_SHIFT) { flags.insert(.shift) }
        if held(VK_CONTROL) { flags.insert(.control) }
        if held(VK_MENU) { flags.insert(.option) }
        if held(VK_LWIN) || held(VK_RWIN) { flags.insert(.command) }
        if GetKeyState(VK_CAPITAL) & 1 != 0 { flags.insert(.capsLock) }
        return flags
    }

    private static func scanCode(_ lParam: LPARAM) -> (UInt32, Bool) {
        (UInt32(truncatingIfNeeded: (lParam >> 16) & 0xFF), lParam & (1 << 24) != 0)
    }

    /// Do what reading a message asked of `window`.
    @MainActor
    package static func perform(_ effect: WindowsInputEffect, on window: HWND) {
        switch effect {
        case .trackLeave:
            var track = unsafe TRACKMOUSEEVENT()
            unsafe track.cbSize = DWORD(MemoryLayout<TRACKMOUSEEVENT>.size)
            unsafe track.dwFlags = DWORD(TME_LEAVE)
            unsafe track.hwndTrack = window
            _ = unsafe TrackMouseEvent(&track)
        case .capture:
            _ = unsafe SetCapture(window)
        case .release:
            _ = ReleaseCapture()
        }
    }

    /// The text a key typed: the character messages TranslateMessage posted
    /// for it, which follow the key's own message in the queue.
    @MainActor
    package static func typedCharacters(_ window: HWND) -> String? {
        var units: [UInt16] = []
        var message = unsafe MSG()
        while unsafe PeekMessageW(&message, window, UINT(WM_CHAR), UINT(WM_CHAR), UINT(PM_REMOVE)) {
            units.append(UInt16(truncatingIfNeeded: unsafe message.wParam))
        }
        let text = String(decoding: units, as: UTF16.self)
        // Control characters name keys rather than text.
        guard !text.isEmpty,
            !text.unicodeScalars.allSatisfy({ $0.value < 0x20 || $0.value == 0x7F })
        else { return nil }
        return text
    }
}

package enum WindowsInputTranslation {
    /// The BitmeadowUI events for one record: a pointer's first move over the
    /// window enters it before it moves.
    package static func events(_ record: WindowsInputRecord) -> [Event] {
        let location = record.location
        let timestamp = record.timestampNanoseconds
        let modifiers = record.modifiers
        switch record.kind {
        case .pointerDown(let button, let clickCount):
            return [
                Event(
                    type: .pointerDown, modifierFlags: modifiers, location: location,
                    timestampNanoseconds: timestamp, button: button,
                    activeButtons: record.buttons, pressure: 1, pointerTool: .mouse,
                    clickCount: clickCount)
            ]
        case .pointerUp(let button):
            return [
                Event(
                    type: .pointerUp, modifierFlags: modifiers, location: location,
                    timestampNanoseconds: timestamp, button: button,
                    activeButtons: record.buttons, pressure: 0, pointerTool: .mouse,
                    clickCount: 1)
            ]
        case .pointerMoved(let entered):
            let moved = Event(
                type: record.buttons.isEmpty ? .pointerMoved : .pointerDragged,
                modifierFlags: modifiers, location: location,
                timestampNanoseconds: timestamp, activeButtons: record.buttons,
                pointerTool: .mouse)
            guard entered else { return [moved] }
            return [
                Event(
                    type: .pointerEntered, modifierFlags: modifiers, location: location,
                    timestampNanoseconds: timestamp, pointerTool: .mouse),
                moved,
            ]
        case .pointerExited:
            return [
                Event(
                    type: .pointerExited, modifierFlags: modifiers, location: location,
                    timestampNanoseconds: timestamp, pointerTool: .mouse)
            ]
        case .wheel(let vertical, let horizontal):
            // A detent away from the user scrolls content back, toward its
            // start, which a BitmeadowUI scroll reports as a negative delta.
            let detentsY = -vertical
            let detentsX = horizontal
            return [
                Event(
                    type: .scrollWheel, modifierFlags: modifiers, location: location,
                    timestampNanoseconds: timestamp,
                    scrollDeltaX: detentsX, scrollDeltaY: detentsY,
                    scrollSource: .wheel,
                    scrollDetentsX: detentsX, scrollDetentsY: detentsY)
            ]
        case .keyDown(let scanCode, let extended, let characters, let isRepeat):
            return [
                Event(
                    type: .keyDown, modifierFlags: modifiers, location: location,
                    timestampNanoseconds: timestamp,
                    keyCode: physicalKey(scanCode: scanCode, extended: extended),
                    characters: characters, isARepeat: isRepeat)
            ]
        case .keyUp(let scanCode, let extended):
            return [
                Event(
                    type: .keyUp, modifierFlags: modifiers, location: location,
                    timestampNanoseconds: timestamp,
                    keyCode: physicalKey(scanCode: scanCode, extended: extended))
            ]
        }
    }

    /// The key at a scan code of set 1, which Windows reports for every
    /// keyboard. The navigation keys share codes with the keypad's and carry
    /// the extended flag.
    package static func physicalKey(scanCode: UInt32, extended: Bool) -> PhysicalKey {
        if extended {
            return extendedKeys[scanCode] ?? .unknown
        }
        return keys[scanCode] ?? .unknown
    }

    private static let extendedKeys: [UInt32: PhysicalKey] = [
        0x1C: .return, 0x52: .insert, 0x53: .forwardDelete, 0x47: .home, 0x4F: .end,
        0x49: .pageUp, 0x51: .pageDown, 0x48: .upArrow, 0x4B: .leftArrow,
        0x4D: .rightArrow, 0x50: .downArrow,
    ]

    private static let keys: [UInt32: PhysicalKey] = [
        0x01: .escape, 0x0E: .delete, 0x0F: .tab, 0x1C: .return, 0x39: .space,

        0x02: .digit1, 0x03: .digit2, 0x04: .digit3, 0x05: .digit4, 0x06: .digit5,
        0x07: .digit6, 0x08: .digit7, 0x09: .digit8, 0x0A: .digit9, 0x0B: .digit0,

        0x0C: .minus, 0x0D: .equal, 0x1A: .leftBracket, 0x1B: .rightBracket,
        0x2B: .backslash, 0x27: .semicolon, 0x28: .quote, 0x29: .grave,
        0x33: .comma, 0x34: .period, 0x35: .slash,

        0x10: .letterQ, 0x11: .letterW, 0x12: .letterE, 0x13: .letterR, 0x14: .letterT,
        0x15: .letterY, 0x16: .letterU, 0x17: .letterI, 0x18: .letterO, 0x19: .letterP,
        0x1E: .letterA, 0x1F: .letterS, 0x20: .letterD, 0x21: .letterF, 0x22: .letterG,
        0x23: .letterH, 0x24: .letterJ, 0x25: .letterK, 0x26: .letterL,
        0x2C: .letterZ, 0x2D: .letterX, 0x2E: .letterC, 0x2F: .letterV, 0x30: .letterB,
        0x31: .letterN, 0x32: .letterM,

        0x3B: .f1, 0x3C: .f2, 0x3D: .f3, 0x3E: .f4, 0x3F: .f5, 0x40: .f6,
        0x41: .f7, 0x42: .f8, 0x43: .f9, 0x44: .f10, 0x57: .f11, 0x58: .f12,
    ]
}
#endif
