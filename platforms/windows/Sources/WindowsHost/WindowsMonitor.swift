#if os(Windows)
import WinSDK

/// Reads monitor settings on the window thread when geometry changes.
@MainActor
enum WindowsMonitor {
    /// `ENUM_CURRENT_SETTINGS`, `(DWORD)-1`, which Swift does not import.
    private static let currentSettings = DWORD.max

    /// The refresh interval of the monitor `window` shows on, in
    /// nanoseconds. A monitor that reports its hardware default refresh
    /// counts as 60 Hz.
    static func refreshInterval(of window: HWND) -> UInt64 {
        var hertz: UInt32 = 0
        if let monitor = unsafe MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTOPRIMARY)) {
            var info = MONITORINFOEXW()
            var mode = DEVMODEW()
            mode.dmSize = WORD(MemoryLayout<DEVMODEW>.size)
            let found = withUnsafeMutablePointer(to: &info) { pointer in
                unsafe pointer.withMemoryRebound(to: MONITORINFO.self, capacity: 1) {
                    // Initialize the common header through the same type
                    // GetMonitorInfoW takes. Swift 6.4.4 crashes emitting the
                    // inherited MONITORINFOEXW setter with library evolution.
                    unsafe $0.pointee.cbSize = DWORD(MemoryLayout<MONITORINFOEXW>.size)
                    return unsafe GetMonitorInfoW(monitor, $0)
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
