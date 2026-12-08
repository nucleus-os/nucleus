#if os(Linux)
import Foundation
import Testing

@testable import ColliderWorkspaceCommands
@testable import ColliderLinuxOperations

@Test
func plainRunBuildsTheDebugSessionWithoutInstrumentation() throws {
    let options = try parsedRunOptions([])

    #expect(options.build)
    #expect(options.effectiveOptimization == .debug)
    #expect(!options.tracy)
    #expect(options.sanitizer == nil)
    #expect(options.compositorArguments.isEmpty)
    #expect(options.buildOptions.identity == "debug-plain-unsanitized")
}

@Test
func runParsesAUnifiedInstrumentedCapture() throws {
    let options = try parsedRunOptions([
        "--tracy",
        "--seconds", "20",
        "--scale", "1.25",
        "--sanitize", "address",
        "--vk-validation",
        "--present-mode", "mailbox_latest_wins",
        "--optimize", "release",
        "--", "--fixture-output", "DP-1",
    ])

    #expect(options.tracy)
    #expect(options.seconds == 20)
    #expect(options.scale == 1.25)
    #expect(options.sanitizer == .address)
    #expect(options.validation)
    #expect(options.presentMode == .mailboxLatestWins)
    #expect(options.effectiveOptimization == .release)
    #expect(options.compositorArguments == ["--fixture-output", "DP-1"])
    #expect(options.buildOptions.identity == "release-tracy-address")
}

@Test
func runPassesItsSessionSettingsToTheSessionLauncher() throws {
    let options = try parsedRunOptions([
        "--tracy",
        "--scale", "1.5",
        "--present-mode", "mailbox_latest_wins",
        "--vk-validation",
        "--trace-diagnostics",
        "--drm-device", "/dev/dri/renderD129",
        "--wallpaper", "~/Pictures/typed.jpeg",
    ])
    var configuredOptions = options
    configuredOptions.xwaylandExecutablePath = "/usr/bin/Xwayland"
    #expect(
        configuredOptions.sessionArguments == [
            "--output-scale", "1.5",
            "--present-mode", "mailbox-latest-wins",
            "--vulkan-validation",
            "--trace-protocol", "--trace-drm-demand",
            "--drm-device", "/dev/dri/renderD129",
            "--wallpaper", "~/Pictures/typed.jpeg",
            "--xwayland", "/usr/bin/Xwayland",
        ])
}

@Test
func scaleIsAvailableInEveryRunModeAndRejectsInvalidValues() throws {
    #expect(try parsedRunOptions(["--scale", "2"]).scale == 2)
    #expect(
        try parsedRunOptions([
            "--tracy", "--scale", "1.5",
        ]).scale == 1.5)
    #expect(
        try parsedRunOptions([
            "--sanitize", "thread", "--scale", "1.25",
        ]).scale == 1.25)

    for invalid in [0.0, -1.0, .nan, .infinity] {
        var options = try RunOptions.parse([])
        options.scale = invalid
        #expect(throws: WorkspaceFailure.self) {
            try options.validated()
        }
    }
    #expect(throws: (any Error).self) {
        try RunOptions.parse(["--scale", "not-a-number"])
    }
}

@Test
func tracyDefaultsToAReleaseRuntime() throws {
    let options = try parsedRunOptions(["--tracy"])

    #expect(options.effectiveOptimization == .release)
    #expect(options.buildOptions.identity == "release-tracy-unsanitized")
}

@Test
func durationIsAvailableWithoutTracy() throws {
    let options = try parsedRunOptions(["--seconds", "5"])
    #expect(options.seconds == 5)
    #expect(!options.tracy)
    #expect(options.effectiveOptimization == .debug)

    #expect(
        try parsedRunOptions([
            "--sanitize", "address", "--seconds", "5",
        ]).seconds == 5)
    #expect(
        try parsedRunOptions([
            "--valgrind", "--seconds", "5",
        ]).seconds == 5)

    var invalid = try RunOptions.parse([])
    invalid.seconds = 0
    #expect(throws: WorkspaceFailure.self) {
        try invalid.validated()
    }
}

@Test
func tracyCaptureOptionsRequireTracy() throws {
    var options = try RunOptions.parse([])
    options.host = "192.0.2.10"
    options.valgrind = true
    #expect(throws: WorkspaceFailure.self) {
        try options.validated()
    }
}

@Test
func valgrindRejectsCompilerSanitizersAndTracy() throws {
    var sanitizer = try RunOptions.parse([])
    sanitizer.valgrind = true
    sanitizer.sanitizer = .thread
    #expect(throws: WorkspaceFailure.self) {
        try sanitizer.validated()
    }

    var tracy = try RunOptions.parse([])
    tracy.valgrind = true
    tracy.tracy = true
    #expect(throws: WorkspaceFailure.self) {
        try tracy.validated()
    }
}

@Test
func runtimeBuildMetadataDistinguishesInstrumentedArtifacts() {
    let plain = RuntimeBuildSelection()
    let address = RuntimeBuildSelection(sanitizer: .address)

    #expect(plain.metadata != address.metadata)
    #expect(plain.identity == "debug-plain-unsanitized")
    #expect(address.identity == "debug-plain-address")
}

private func parsedRunOptions(_ arguments: [String]) throws -> RunOptions {
    try RunOptions.parse(arguments).validated()
}
#endif
