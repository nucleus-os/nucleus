#if os(macOS)
import ArgumentParser
import ColliderCore
import CoreColliderRecipe
import Darwin
import Foundation
import SystemPackage

/// The macOS host apps `collider run` builds and launches.
///
/// Closed, because each one is a build selection and a declared output: an app
/// the graph does not build has no executable to launch.
package enum MacOSRunnableApp: String, CaseIterable, ExpressibleByArgument, Sendable {
    case macSample = "mac-sample"

    /// The `collider build` selection that produces the app.
    package var buildSelection: String { rawValue }

    package var buildTask: TaskID {
        switch self {
        case .macSample: CoreTaskIDs.macSample
        }
    }

    package var executableSlot: OutputSlotID {
        switch self {
        case .macSample: CoreColliderRecipe.macSampleExecutable
        }
    }
}

/// What one `collider run` does, decided from its arguments alone.
package struct MacOSRunPlan: Equatable, Sendable {
    package let app: MacOSRunnableApp
    /// The `collider build` invocation that produces the app, or nil when the
    /// run launches what the last build left.
    package let buildArguments: [String]?
    package let appArguments: [String]

    package init(app: MacOSRunnableApp, build: Bool, appArguments: [String]) {
        self.app = app
        // Typed as the ordinary build of a selection, so the builder launcher
        // receives the command words it already admits and nothing of this
        // invocation's own argument vector.
        self.buildArguments = build ? ["build", app.buildSelection] : nil
        self.appArguments = appArguments
    }

    /// The launched app's argument vector, its own path first.
    package func launchArguments(executable: FilePath) -> [String] {
        [executable.string] + appArguments
    }

    /// The executable the build task declares, from the catalog.
    package func executable(in catalog: ComponentCatalog) throws -> FilePath {
        guard let task = catalog.tasks.first(where: { $0.id == app.buildTask }),
            let slot = task.outputSlots.first(where: { $0.id == app.executableSlot })
        else {
            throw WorkspaceFailure.message(
                "the catalog declares no executable for \(app.rawValue)")
        }
        return slot.path
    }
}

/// Builds a macOS host app and launches it in this login session.
///
/// The build is an ordinary `collider build`, run as a child so that it crosses
/// to the builder identity exactly as one typed by hand would. The launch stays
/// here: an AppKit app needs the invoking user's window-server session, which
/// the builder identity does not have. So this command takes no admission and
/// never crosses itself; the child build does both.
package struct MacOSRun: ColliderInspectionCommand {
    package static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Build a macOS host app and launch it in this login session.")

    @OptionGroup package var outputOptions: CommandOutputOptions
    @Argument(help: "The app to launch: mac-sample.")
    var app: MacOSRunnableApp
    @Flag(name: .customLong("no-build"), help: "Launch what the last build produced.")
    var noBuild = false
    @Argument(parsing: .postTerminator, help: "Arguments for the app, after '--'.")
    var appArguments: [String] = []

    package init() {}

    package var plan: MacOSRunPlan {
        MacOSRunPlan(app: app, build: !noBuild, appArguments: appArguments)
    }

    package mutating func run(in context: WorkspaceContext) async throws {
        let plan = plan
        if let buildArguments = plan.buildArguments {
            try await runChildCollider(arguments: buildArguments, workspaceRoot: context.root)
        }
        let catalog = try await ComponentRegistry(context: context).componentCatalog()
        let executable = try plan.executable(in: catalog)
        guard FileManager.default.isExecutableFile(atPath: executable.string) else {
            throw WorkspaceFailure.message(
                "\(plan.app.rawValue) has not been built at \(executable); "
                    + "run 'collider run \(plan.app.rawValue)' without --no-build")
        }
        try replaceProcess(with: plan.launchArguments(executable: executable))
    }
}

/// Runs this Collider executable again with `arguments`, streaming its output,
/// and fails with its status.
///
/// The child inherits the launcher's environment, so it is admitted as an
/// installed-command invocation and makes its own decision to cross.
private func runChildCollider(arguments: [String], workspaceRoot: FilePath) async throws {
    guard let executable = Bundle.main.executablePath else {
        throw WorkspaceFailure.message("cannot locate the running Collider executable")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = URL(fileURLWithPath: workspaceRoot.string)
    let status: Int32 = try await withCheckedThrowingContinuation { continuation in
        process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            continuation.resume(throwing: error)
        }
    }
    guard status == 0 else {
        throw WorkspaceFailure.message(
            "'collider \(arguments.joined(separator: " "))' failed with status \(status)")
    }
}

/// Replaces this process with the app, so it owns the terminal, receives
/// signals directly, and exits with its own status.
private func replaceProcess(with arguments: [String]) throws -> Never {
    // The C entry point takes a null-terminated vector of C strings, which has
    // no safe Swift spelling. Every pointer is owned by this process and
    // outlives the call, which either replaces the process or returns having
    // done nothing.
    var pointers = unsafe arguments.map { unsafe strdup($0) }
    unsafe pointers.append(nil)
    unsafe execv(arguments[0], &pointers)
    let reason = unsafe String(cString: strerror(errno))
    throw WorkspaceFailure.message("could not launch \(arguments[0]): " + reason)
}
#endif
