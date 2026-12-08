import ColliderWorkspaceCommands
import Foundation
import SystemPackage

/// The runtime prefix `collider run` launches.
struct DevelopmentRuntime {
    let prefix: URL

    var session: URL { prefix.appendingPathComponent("bin/nucleus-session") }
    var sessionSupervisor: URL {
        prefix.appendingPathComponent("libexec/NucleusSessionSupervisor")
    }
    var configService: URL {
        prefix.appendingPathComponent("libexec/NucleusConfigService")
    }
    var controlService: URL {
        prefix.appendingPathComponent("libexec/NucleusControlService")
    }
    var compositor: URL { prefix.appendingPathComponent("bin/NucleusCompositor") }
    var shell: URL { prefix.appendingPathComponent("bin/NucleusShell") }
    var controlCLI: URL { prefix.appendingPathComponent("bin/nucleus") }
    var pamHelper: URL {
        prefix.appendingPathComponent("libexec/NucleusShellPamHelper")
    }
}

extension DevelopmentRuntime {
    /// Requires a runtime already built for `selection`, for `--no-build`.
    func requireBuilt(for selection: RuntimeBuildSelection) throws {
        for executable in [
            session, sessionSupervisor, configService, controlService,
            compositor, shell, controlCLI, pamHelper,
        ] where !FileManager.default.isExecutableFile(atPath: executable.path) {
            throw WorkspaceFailure.message(
                "no development runtime is built at \(prefix.path); rerun without --no-build")
        }
        let metadata = prefix.appendingPathComponent("share/nucleus/runtime-build.txt")
        guard let built = try? String(contentsOf: metadata, encoding: .utf8),
            built == selection.metadata
        else {
            throw WorkspaceFailure.message(
                "the built development runtime does not match the requested build; "
                    + "rerun without --no-build")
        }
    }
}
