import ArgumentParser
import ColliderWorkspaceCommands
import Foundation
import Glibc
import NucleusSessionProtocol
import SystemPackage

enum OptimizationMode: String, Equatable, ExpressibleByArgument {
    case debug
    case release

    var runtimeOptimization: RuntimeOptimization {
        switch self {
        case .debug: .debug
        case .release: .release
        }
    }
}

enum PresentMode: String, Equatable, ExpressibleByArgument {
    case vsync
    case mailboxLatestWins = "mailbox_latest_wins"
}

struct RunOptions: ParsableArguments {
    @Option var output: String?
    @Option var name: String?
    @Option var host: String?
    @Option var port: Int?
    @Option var seconds: Int?
    @Option var scale: Double?
    @Option(name: .customLong("present-mode")) var presentMode: PresentMode?
    @Option(name: .customLong("drm-device")) var drmDevice: String?
    @Option var wallpaper: String?
    @Flag(name: .customLong("no-build")) var noBuild = false
    @Flag(name: .customLong("vk-validation")) var validation = false
    @Flag(name: .customLong("trace-diagnostics")) var diagnostics = false
    @Option(name: .customLong("optimize")) var optimization: OptimizationMode?
    @Flag var tracy = false
    @Flag var valgrind = false
    @Option(name: .customLong("sanitize")) var sanitizer: SanitizerKind?
    @Argument(parsing: .postTerminator) var compositorArguments: [String] = []
    var xwaylandExecutablePath: String?

    var captureOutput: String { output ?? "profiles" }
    var captureName: String { name ?? runtimeTimestamp() }
    var captureHost: String { host ?? "127.0.0.1" }
    var capturePort: Int { port ?? 8086 }
    var build: Bool { !noBuild }

    var buildOptions: RuntimeBuildSelection {
        RuntimeBuildSelection(
            optimization: effectiveOptimization,
            tracy: tracy,
            sanitizer: sanitizer)
    }

    var effectiveOptimization: RuntimeOptimization {
        optimization?.runtimeOptimization ?? (tracy ? .release : .debug)
    }

    func validated() throws -> RunOptions {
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
        try validateSessionConfiguration()
        return self
    }
}

func runtimeTimestamp() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
    return formatter.string(from: Date())
}

extension PresentMode {
    var sessionValue: SessionPresentMode {
        switch self {
        case .vsync: .vsync
        case .mailboxLatestWins: .mailboxLatestWins
        }
    }
}

extension RunOptions {
    var sessionConfiguration: SessionConfiguration {
        get throws {
            try SessionConfiguration(
                outputScale: scale ?? 1,
                presentMode: (presentMode ?? .vsync).sessionValue,
                enableVulkanValidation: validation,
                traceProtocol: diagnostics,
                traceDrmDemand: diagnostics,
                drmDevicePath: drmDevice,
                wallpaperPath: wallpaper,
                xwaylandExecutablePath: xwaylandExecutablePath)
        }
    }

    private func validateSessionConfiguration() throws {
        do {
            _ = try sessionConfiguration
        } catch {
            throw WorkspaceFailure.message("invalid session configuration: \(error)")
        }
    }
}

struct RunCommand {
    let context: WorkspaceContext

    func run(_ options: RunOptions) async throws {
        var options = options
        options.xwaylandExecutablePath = try resolveXwaylandExecutable(
            environment: context.environment)
        try requireLaunchableSeatEnvironment()

        let prefix = URL(context.layout.developmentRuntimeCurrent)
        let store = DevelopmentRuntimeStore()
        let runtime: DevelopmentRuntimeGeneration
        if options.build {
            try await ComponentRegistry(context: context).publishDevelopmentRuntime(
                prefix: FilePath(prefix),
                selection: options.buildOptions)
            runtime = DevelopmentRuntimeGeneration(prefix: prefix)
        } else {
            runtime = try store.existingGeneration(
                prefix: prefix,
                options: options.buildOptions)
        }

        var environment = context.environment
        try configureRuntimeEnvironment(options, environment: &environment)

        if options.tracy {
            if options.build {
                try await ComponentRegistry(context: context).buildTracyReceivers()
            }
            try await ProfileCapture(context: context).run(
                options: options,
                runtime: runtime,
                environment: environment,
                sessionLog: environment["NUCLEUS_RUN_LOG"].map {
                    URL(fileURLWithPath: $0)
                })
            return
        }

        let compositorCommand: [String]
        if options.valgrind {
            let directory = try createOutputDirectory(options)
            let log = directory.appendingPathComponent("valgrind.log")
            compositorCommand =
                [
                    "valgrind",
                    "--tool=memcheck",
                    "--error-exitcode=70",
                    "--log-file=\(log.path)",
                    "--num-callers=40",
                    "--track-origins=yes",
                    "--leak-check=no",
                    runtime.compositor.path,
                ] + options.compositorArguments
            try context.console.diagnostic(
                "valgrind log: \(CommandConsole.render(path: log.path))")
        } else {
            compositorCommand =
                [runtime.compositor.path]
                + options.compositorArguments
        }
        let sessionArguments =
            [
                "--configuration", try options.sessionConfiguration.hexEncoded,
                "--",
            ] + compositorCommand
        try await runSession(
            options: options,
            runtime: runtime,
            arguments: sessionArguments,
            environment: environment)
    }

    private func requireLaunchableSeatEnvironment() throws {
        if context.environment["WAYLAND_DISPLAY"] != nil
            || context.environment["DISPLAY"] != nil
        {
            throw WorkspaceFailure.message(
                "cannot launch the DRM compositor inside an existing Wayland/X11 "
                    + "desktop session; switch to a free virtual terminal or a "
                    + "display-manager session")
        }
    }

    private func configureRuntimeEnvironment(
        _ options: RunOptions,
        environment: inout [String: String]
    ) throws {
        if options.validation {
            let layer = try VulkanValidationLayer.resolve(
                environment: environment)
            layer.applying(to: &environment)
        }
        switch options.sanitizer {
        case .address:
            environment["ASAN_OPTIONS"] =
                "halt_on_error=1:abort_on_error=1:detect_leaks=0:symbolize=1"
        case .undefined:
            environment["UBSAN_OPTIONS"] =
                "halt_on_error=1:abort_on_error=1:print_stacktrace=1"
        case .thread:
            environment["TSAN_OPTIONS"] =
                "halt_on_error=1:abort_on_error=1:history_size=7:second_deadlock_stack=1"
        case nil:
            break
        }
    }

    private func createOutputDirectory(_ options: RunOptions) throws -> URL {
        let compositor = context.layout.compositor
        let root = URL(
            fileURLWithPath: options.captureOutput,
            relativeTo: URL(compositor, isDirectory: true)
        ).standardizedFileURL
        let directory = root.appendingPathComponent(options.captureName)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        return directory
    }

    private func runSession(
        options: RunOptions,
        runtime: DevelopmentRuntimeGeneration,
        arguments: [String],
        environment: [String: String]
    ) async throws {
        if let seconds = options.seconds {
            try context.console.diagnostic(
                "run duration: \(seconds) second"
                    + "\(seconds == 1 ? "" : "s")")
        }
        try await context.run(
            runtime.session.path,
            arguments,
            environmentOverrides: environment,
            timeoutSeconds: options.seconds,
            timeoutIsSuccess: options.seconds != nil,
            terminal: true)
    }
}
