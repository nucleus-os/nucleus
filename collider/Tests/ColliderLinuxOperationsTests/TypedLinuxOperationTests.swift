#if os(Linux)
import Foundation
import Testing

@testable import ColliderLinuxOperations
@testable import ColliderWorkspaceCommands

@Test
func compositorPassthroughRequiresTheTerminatorAndRemainsOpaque() throws {
    let command = try Run.parse([
        "--scale", "1.5",
        "--",
        "--run-id", "owned-by-compositor",
        "--fixture-output", "DP-1",
    ])
    let options = try command.options.validated()
    #expect(options.scale == 1.5)
    #expect(
        options.compositorArguments == [
            "--run-id", "owned-by-compositor",
            "--fixture-output", "DP-1",
        ])

    #expect(throws: (any Error).self) {
        try Run.parse(["--fixture-output", "DP-1"])
    }
}

@Test
func runRejectsUnknownBoundedValues() {
    for arguments in [
        ["--optimize", "fast"],
        ["--sanitize", "memory"],
        ["--present-mode", "immediate"],
    ] {
        #expect(throws: (any Error).self) {
            try Run.parse(arguments)
        }
    }
}

@Test
func developmentRuntimeUsesTheRelocatableFrameworkLayout() {
    let runtime = DevelopmentRuntimeGeneration(
        prefix: URL(fileURLWithPath: "/runtime", isDirectory: true))

    #expect(runtime.compositor.path == "/runtime/bin/NucleusCompositor")
    #expect(runtime.shell.path == "/runtime/bin/NucleusShell")
    #expect(runtime.controlCLI.path == "/runtime/bin/nucleus")
    #expect(
        runtime.configService.path
            == "/runtime/libexec/NucleusConfigService")
    #expect(
        runtime.controlService.path
            == "/runtime/libexec/NucleusControlService")
    #expect(
        runtime.sessionSupervisor.path
            == "/runtime/libexec/NucleusSessionSupervisor")
    #expect(
        runtime.pamHelper.path
            == "/runtime/libexec/NucleusShellPamHelper")
}
#endif
