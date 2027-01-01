@_exported import BitmeadowAnimation
@_exported import BitmeadowApp
@_exported import BitmeadowDiagnostics
@_exported import BitmeadowGeometry
@_exported import BitmeadowGraphics
@_exported import BitmeadowUI

#if os(macOS)
@_exported import BitmeadowMetal
internal import MacHost
#elseif os(iOS)
internal import UIKitHost
#endif

#if os(Linux)
@_exported import BitmeadowDmaBuf
internal import LinuxHost
#endif

#if os(Windows)
internal import WindowsHost
#endif

// The application entry point lives here rather than in `BitmeadowApp` because
// choosing a platform host is the umbrella's job: `BitmeadowApp` owns the `App`
// vocabulary and the launch sequence and depends on no platform host, while this
// module links the host its platform runs on: UIKit on iOS, AppKit on macOS, the
// Wayland host on Linux and the Win32 host on Windows, so `@main struct MyApp: App` launches with no
// host-installation code. Elsewhere the host whose loop owns the process
// installs itself through `BitmeadowAppRuntime.installHost` before the app's
// `main()` runs. On every platform an installed host takes precedence over the
// default.

extension App {
    /// The `@main` entry: construct the app, materialize its scenes into the
    /// platform host, and hand off. Does not return until the host's `run()`
    /// does — on macOS, Linux and Windows, until the application terminates.
    @MainActor
    public static func main() {
        #if os(macOS)
        BitmeadowAppRuntime.launch(Self.self) { MacApplicationAssembly.makeHost() }
        #elseif os(iOS)
        UIKitApplicationDelegate.launch(Self.self)
        #elseif os(Linux)
        BitmeadowAppRuntime.launch(Self.self) {
            LinuxApplicationAssembly.run(Self.self)
        }
        #elseif os(Windows)
        BitmeadowAppRuntime.launch(Self.self) { WindowsApplicationAssembly.makeHost() }
        #else
        BitmeadowAppRuntime.launch(Self.self)
        #endif
    }
}
