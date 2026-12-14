@_exported import NucleusAnimation
@_exported import NucleusApp
@_exported import NucleusDiagnostics
@_exported import NucleusGeometry
@_exported import NucleusGraphics
@_exported import NucleusUI

#if os(macOS)
@_exported import NucleusMetal
internal import NucleusMacHost
#endif

#if os(Linux)
@_exported import NucleusDmaBuf
internal import NucleusLinuxHost
#endif

// The application entry point lives here rather than in `NucleusApp` because
// choosing a platform host is the umbrella's job: `NucleusApp` owns the `App`
// vocabulary and the launch sequence and depends on no platform host, while this
// module links the host its platform runs on: the AppKit host on macOS and the
// Wayland host on Linux, so `@main struct MyApp: App` launches with no
// host-installation code. Elsewhere the host whose loop owns the process
// installs itself through `NucleusAppRuntime.installHost` before the app's
// `main()` runs. On every platform an installed host takes precedence over the
// default.

extension App {
    /// The `@main` entry: construct the app, materialize its scenes into the
    /// platform host, and hand off. Does not return until the host's `run()`
    /// does — on macOS and Linux, until the application terminates.
    @MainActor
    public static func main() {
        #if os(macOS)
        NucleusAppRuntime.launch(Self.self, defaultHost: MacApplicationAssembly.makeHost)
        #elseif os(Linux)
        NucleusAppRuntime.launch(Self.self, defaultHost: LinuxApplicationAssembly.makeHost)
        #else
        NucleusAppRuntime.launch(Self.self)
        #endif
    }
}
