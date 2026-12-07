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
#endif
