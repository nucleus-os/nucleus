// The Windows host's frame pacing. A window that renders continuously gets
// one frame per refresh of the monitor it shows on, timed by a
// high-resolution waitable timer the message loop waits on beside input and
// main-queue work. Presentation blocking alone does not pace a frame: a
// compositor that drops or copies frames returns at once, as Proton's does.

#if os(Windows)
import NucleusPresentation
import WinSDK

@MainActor
@safe final class WindowsFrameClock {
    /// Signaled at the next refresh while a frame waits for it.
    let timer: HANDLE
    /// When the next frame is due, on the performance counter's clock.
    private var next: UInt64 = 0

    init?() {
        let timer = unsafe CreateWaitableTimerExW(
            nil, nil, DWORD(CREATE_WAITABLE_TIMER_HIGH_RESOLUTION),
            DWORD(TIMER_MODIFY_STATE) | DWORD(SYNCHRONIZE))
        guard let timer = unsafe timer else { return nil }
        unsafe self.timer = timer
    }

    isolated deinit {
        _ = unsafe CloseHandle(timer)
    }

    /// The target of the frame due at `now` for a display refreshing every
    /// `interval` nanoseconds. Nil when the next refresh has not come, with
    /// the timer armed for it. A frame late by more than a refresh starts
    /// the cadence again from `now`.
    func due(now: UInt64, interval: UInt64) -> FrameTarget? {
        if next > now {
            // A relative due time, in negative hundreds of nanoseconds.
            var due = LARGE_INTEGER()
            unsafe due.QuadPart = -Int64(clamping: (next - now + 99) / 100)
            _ = unsafe SetWaitableTimer(timer, &due, 0, nil, nil, false)
            return nil
        }
        next = now >= next + interval ? now + interval : next + interval
        return FrameTarget(
            presentationNanoseconds: next, deadlineNanoseconds: nil,
            refreshIntervalNanoseconds: interval)
    }

    /// `ENUM_CURRENT_SETTINGS`, `(DWORD)-1`, which Swift does not import.
    private static let currentSettings = DWORD.max

    /// The refresh interval of the monitor `window` shows on, in
    /// nanoseconds. A monitor that reports its hardware default refresh
    /// counts as 60 Hz.
    static func refreshInterval(of window: HWND) -> UInt64 {
        var hertz: UInt32 = 0
        if let monitor = unsafe MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTOPRIMARY)) {
            var info = MONITORINFOEXW()
            info.cbSize = DWORD(MemoryLayout<MONITORINFOEXW>.size)
            var mode = DEVMODEW()
            mode.dmSize = WORD(MemoryLayout<DEVMODEW>.size)
            let found = withUnsafeMutablePointer(to: &info) { pointer in
                unsafe pointer.withMemoryRebound(to: MONITORINFO.self, capacity: 1) {
                    unsafe GetMonitorInfoW(monitor, $0)
                }
            }
            if found {
                let read = withUnsafePointer(to: &info.szDevice) { device in
                    unsafe device.withMemoryRebound(to: WCHAR.self, capacity: Int(CCHDEVICENAME)) {
                        unsafe EnumDisplaySettingsW($0, Self.currentSettings, &mode)
                    }
                }
                if read { hertz = mode.dmDisplayFrequency }
            }
        }
        // 0 and 1 name the hardware's default refresh.
        return 1_000_000_000 / UInt64(hertz > 1 ? hertz : 60)
    }
}
#endif
