// What the host reads of Windows' personalization and accessibility
// settings. Windows broadcasts WM_SETTINGCHANGE to top-level windows when
// one changes, and the host reads them all again.

#if os(Windows)
import WindowsTranslation
import WinSDK

@MainActor
enum WindowsSystemSettings {
    static func appearance() -> WindowsAppearanceInput {
        let personalize = #"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"#
        var contrast = unsafe HIGHCONTRASTW()
        unsafe contrast.cbSize = UINT(MemoryLayout<HIGHCONTRASTW>.size)
        let readContrast = unsafe SystemParametersInfoW(
            UINT(SPI_GETHIGHCONTRAST), contrast.cbSize, &contrast, 0)
        let flags = unsafe contrast.dwFlags
        let highContrast = readContrast && flags & DWORD(HCF_HIGHCONTRASTON) != 0
        var animates: WindowsBool = 1
        if !(unsafe SystemParametersInfoW(UINT(SPI_GETCLIENTAREAANIMATION), 0, &animates, 0)) {
            animates = 1
        }
        return WindowsAppearanceInput(
            appsUseLightTheme: (value(personalize, "AppsUseLightTheme") ?? 1) != 0,
            accentColor: value(#"Software\Microsoft\Windows\DWM"#, "AccentColor"),
            highContrast: highContrast,
            animatesClientArea: animates != 0,
            enablesTransparency: (value(personalize, "EnableTransparency") ?? 1) != 0,
            textScalePercent: Int(
                value(#"Software\Microsoft\Accessibility"#, "TextScaleFactor") ?? 100))
    }

    /// A DWORD of the user's registry; nil when Windows holds none.
    private static func value(_ key: String, _ name: String) -> UInt32? {
        var data: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        let status = key.withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) { name in
                // HKEY_CURRENT_USER.
                unsafe RegGetValueW(
                    HKEY(bitPattern: 0x8000_0001), key, name, DWORD(RRF_RT_REG_DWORD), nil,
                    &data, &size)
            }
        }
        return status == ERROR_SUCCESS ? data : nil
    }

    /// Draw the window's title bar dark when the scheme is.
    static func applyFrame(_ window: HWND, dark: Bool) {
        var value: WindowsBool = dark ? 1 : 0
        // DWMWA_USE_IMMERSIVE_DARK_MODE.
        _ = unsafe DwmSetWindowAttribute(
            window, DWORD(20), &value, DWORD(MemoryLayout<WindowsBool>.size))
    }
}

/// Win32's BOOL.
typealias WindowsBool = Int32
#endif
