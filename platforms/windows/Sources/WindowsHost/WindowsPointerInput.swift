// What the host reads of a WM_POINTER message. Touch and pen arrive as
// pointer messages; the mouse and the touchpad keep the messages Windows
// sends for them when DefWindowProc receives theirs.

#if os(Windows)
import BitmeadowUI
import WindowsTranslation
import WinSDK

enum WindowsPointerInput {
    /// `WM_POINTERUPDATE` through `WM_POINTERCAPTURECHANGED`.
    static let messages: [UINT: WindowsPointerSample.Message] = [
        0x0245: .update, 0x0246: .down, 0x0247: .up, 0x0249: .entered, 0x024A: .left,
        0x024C: .captureLost,
    ]

    /// The touch or pen sample a pointer message carries, in the window's
    /// points; nil for the mouse and the touchpad, and for a pointer whose
    /// information Windows no longer holds.
    static func sample(
        _ message: WindowsPointerSample.Message, wParam: WPARAM, window: HWND, scale: Double,
        timestamp: UInt64
    ) -> WindowsPointerSample? {
        let pointerID = UInt32(truncatingIfNeeded: wParam & 0xFFFF)
        var type = POINTER_INPUT_TYPE(0)
        guard unsafe GetPointerType(pointerID, &type) else { return nil }
        var info = unsafe POINTER_INFO()
        var penFlags: UInt32 = 0
        var pressure: UInt32 = 0
        let device: WindowsPointerSample.Device
        switch Int32(type) {
        case 2:  // PT_TOUCH
            device = .touch
            guard unsafe GetPointerInfo(pointerID, &info) else { return nil }
        case 3:  // PT_PEN
            device = .pen
            var pen = unsafe POINTER_PEN_INFO()
            guard unsafe GetPointerPenInfo(pointerID, &pen) else { return nil }
            unsafe info = pen.pointerInfo
            unsafe penFlags = pen.penFlags
            unsafe pressure = pen.pressure
        default:
            return nil
        }
        var point = unsafe info.ptPixelLocation
        _ = unsafe ScreenToClient(window, &point)
        return unsafe WindowsPointerSample(
            device: device, message: message, pointerID: pointerID,
            sourceDevice: UInt64(UInt(bitPattern: info.sourceDevice)),
            location: Point(x: Double(point.x) / scale, y: Double(point.y) / scale),
            timestampNanoseconds: timestamp, modifiers: WindowsInputState.modifiers(),
            flags: UInt32(info.pointerFlags), penFlags: penFlags, pressure: pressure)
    }
}
#endif
