import ArgumentParser
import ColliderWorkspaceCommands
import Foundation
import Glibc
import SystemPackage

package struct RunCommand {
    let context: WorkspaceContext

    package init(context: WorkspaceContext) {
        self.context = context
    }

    package func run(_ options: RunOptions) async throws {
        var options = options
        options.xwaylandExecutablePath = try resolveXwaylandExecutable(
            environment: context.environment)
        try requireLaunchableSeatEnvironment()

        let runtime = DevelopmentRuntime(prefix: URL(context.layout.developmentRuntime))
        if options.build {
            try await ComponentRegistry(context: context).buildDevelopmentRuntime(
                selection: options.buildOptions)
        } else {
            try runtime.requireBuilt(for: options.buildOptions)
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
            options.sessionArguments + ["--"] + compositorCommand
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
        runtime: DevelopmentRuntime,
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
