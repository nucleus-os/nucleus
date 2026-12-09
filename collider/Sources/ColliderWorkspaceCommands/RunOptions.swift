import ArgumentParser
import Foundation

package enum OptimizationMode: String, Equatable, ExpressibleByArgument {
    case debug
    case release

    package var runtimeOptimization: RuntimeOptimization {
        switch self {
        case .debug: .debug
        case .release: .release
        }
    }
}

package enum PresentMode: String, Equatable, ExpressibleByArgument {
    case vsync
    case mailboxLatestWins = "mailbox_latest_wins"
}

/// The options of `collider run`. They parse and validate on every host, so
/// the command tree is the same everywhere; only Linux launches a session.
package struct RunOptions: ParsableArguments {
    package init() {}

    @Option package var output: String?
    @Option package var name: String?
    @Option package var host: String?
    @Option package var port: Int?
    @Option package var seconds: Int?
    @Option package var scale: Double?
    @Option(name: .customLong("present-mode")) package var presentMode: PresentMode?
    @Option(name: .customLong("drm-device")) package var drmDevice: String?
    @Option package var wallpaper: String?
    @Flag(name: .customLong("no-build")) package var noBuild = false
    @Flag(name: .customLong("vk-validation")) package var validation = false
    @Flag(name: .customLong("trace-diagnostics")) package var diagnostics = false
    @Option(name: .customLong("optimize")) package var optimization: OptimizationMode?
    @Flag package var tracy = false
    @Flag package var valgrind = false
    @Option(name: .customLong("sanitize")) package var sanitizer: SanitizerKind?
    @Argument(parsing: .postTerminator) package var compositorArguments: [String] = []
    package var xwaylandExecutablePath: String?

    package var captureOutput: String { output ?? "profiles" }
    package var captureName: String { name ?? runtimeTimestamp() }
    package var captureHost: String { host ?? "127.0.0.1" }
    package var capturePort: Int { port ?? 8086 }
    package var build: Bool { !noBuild }

    package var buildOptions: RuntimeBuildSelection {
        RuntimeBuildSelection(
            optimization: effectiveOptimization,
            tracy: tracy,
            sanitizer: sanitizer)
    }

    package var effectiveOptimization: RuntimeOptimization {
        optimization?.runtimeOptimization ?? (tracy ? .release : .debug)
    }

    package func validated() throws -> RunOptions {
        if !(1...65_535).contains(capturePort) {
            throw WorkspaceFailure.message("invalid Tracy port")
        }
        if let seconds, seconds <= 0 {
            throw WorkspaceFailure.message("--seconds must be positive")
        }
        if let scale, !scale.isFinite || scale <= 0 {
            throw WorkspaceFailure.message(
                "--scale must be a positive finite number")
        }
        if (output != nil || name != nil) && !tracy && !valgrind {
            throw WorkspaceFailure.message(
                "capture options require --tracy (or --valgrind for --output/--name)")
        }
        if (host != nil || port != nil) && !tracy {
            throw WorkspaceFailure.message(
                "Tracy capture options require --tracy")
        }
        if valgrind && tracy {
            throw WorkspaceFailure.message("--valgrind and --tracy cannot be combined")
        }
        if valgrind && sanitizer != nil {
            throw WorkspaceFailure.message("--valgrind and --sanitize cannot be combined")
        }
        return self
    }
}

package func runtimeTimestamp() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
    return formatter.string(from: Date())
}

extension PresentMode {
    /// The value of the session launcher's `--present-mode` option.
    package var sessionValue: String {
        switch self {
        case .vsync: "vsync"
        case .mailboxLatestWins: "mailbox-latest-wins"
        }
    }
}

extension RunOptions {
    /// The session launcher's options for this run; the session supervisor
    /// validates them.
    package var sessionArguments: [String] {
        var arguments = [
            "--output-scale", String(scale ?? 1),
            "--present-mode", (presentMode ?? .vsync).sessionValue,
        ]
        if validation { arguments.append("--vulkan-validation") }
        if diagnostics { arguments += ["--trace-protocol", "--trace-drm-demand"] }
        if let drmDevice { arguments += ["--drm-device", drmDevice] }
        if let wallpaper { arguments += ["--wallpaper", wallpaper] }
        if let xwaylandExecutablePath { arguments += ["--xwayland", xwaylandExecutablePath] }
        return arguments
    }
}
