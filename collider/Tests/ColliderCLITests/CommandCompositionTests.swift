import ArgumentParser
import Testing

@testable import ColliderCLI
@testable import ColliderWorkspaceCommands

/// Every host parses the same command tree, so the generated skill that
/// documents it is the same on every host; a command a host cannot run says so
/// when it runs.
@Test
func everyHostComposesTheSameCommandTree() {
    let expectedRoot: [ParsableCommand.Type] = [
        Doctor.self, Bootstrap.self, Build.self, Test.self, Verify.self, Check.self,
        Generate.self, Adopt.self, PackageArtifacts.self, Run.self,
        Skill.self,
        Benchmark.self, Clean.self, Cache.self, Tasks.self, Graph.self, Runs.self,
        Logs.self, Status.self,
    ]

    #expect(
        ColliderCommand.configuration.subcommands.map { ObjectIdentifier($0) }
            == expectedRoot.map { ObjectIdentifier($0) })
}

@Test
func runLaunchesASessionAndTakesNoTaskControls() {
    for option in [
        ["--dry-run"],
        ["--rebuild"],
        ["--verbose"],
        ["--quiet"],
        ["--run-id", "not-supported"],
    ] {
        #expect(throws: (any Error).self) {
            try ColliderCommand.parseAsRoot(["run"] + option)
        }
    }
}
