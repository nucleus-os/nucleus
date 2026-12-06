import ColliderCore
import LinuxColliderRecipe
import Testing

@testable import ColliderWorkspaceCommands

/// A lane no sweep selects is verified by nobody. The CEF lane was once added
/// by name for `.build` and not for `.testDefault`, which left its focused Ozone
/// and Viz presenter suites out of the plan entirely -- absent rather than
/// skipped as clean, so no run reported them and nothing failed.
@Test func verifyingEverythingSelectsBothHalvesOfTheCEFLane() {
    let requests = ComponentRegistry.verificationRequests(selection: nil)
    let cef = requests.filter { $0.spelling == "cef" }

    #expect(cef.contains { $0.entrypoint == ComponentEntrypointID.build })
    #expect(cef.contains { $0.entrypoint == ComponentEntrypointID.testDefault })
    #expect(cef.count == 2)
}

@Test func verifyingEverythingBuildsTheStandaloneSDKConsumer() {
    let requests = ComponentRegistry.verificationRequests(selection: "all")
    #expect(requests.contains { $0.spelling == "sdk" && $0.entrypoint == .testDefault })
}

/// Packaging consumes what building and testing produce, so it is asked for
/// last. Order is the only thing expressing that here.
@Test func verificationAsksForPackagingAfterWhatItConsumes() {
    let requests = ComponentRegistry.verificationRequests(selection: nil)
    let packaging = requests.lastIndex { $0.entrypoint == LinuxEntrypoints.packageRuntime }
    let build = requests.firstIndex { $0.entrypoint == ComponentEntrypointID.build }
    let test = requests.firstIndex { $0.entrypoint == ComponentEntrypointID.testDefault }

    #expect(packaging != nil)
    #expect(build != nil)
    #expect(test != nil)
    #expect(build! < packaging!)
    #expect(test! < packaging!)
}

/// A named selection verifies what was named and nothing else. The extra lanes
/// exist because "everything" has to mean everything, not because they are
/// appended unconditionally.
@Test func verifyingOneComponentDoesNotDragInEveryOtherLane() {
    let requests = ComponentRegistry.verificationRequests(selection: "core")

    #expect(requests.allSatisfy { $0.spelling == "core" })
    #expect(
        requests.map(\.entrypoint)
            == [ComponentEntrypointID.build, ComponentEntrypointID.testDefault])
    #expect(ComponentRegistry.verificationCoversEveryLane("all"))
    #expect(ComponentRegistry.verificationCoversEveryLane(nil))
    #expect(!ComponentRegistry.verificationCoversEveryLane("core"))
}
