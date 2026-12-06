#if os(macOS)
@testable import ColliderWorkspaceCommands
import ColliderCore
import CoreColliderRecipe
import SystemPackage
import Testing

@Test func macOSRunBuildsTheAppsSelectionThenLaunchesItWithItsArguments() throws {
    let command = try MacOSRun.parse(["mac-sample", "--", "--verbose", "scene"])
    let plan = command.plan
    #expect(plan.app == .macSample)
    #expect(plan.buildArguments == ["build", "mac-sample"])
    #expect(
        plan.launchArguments(executable: FilePath("/store/NucleusMacSample"))
            == ["/store/NucleusMacSample", "--verbose", "scene"])
}

@Test func macOSRunWithoutBuildLaunchesWhatTheLastBuildLeft() throws {
    let plan = try MacOSRun.parse(["mac-sample", "--no-build"]).plan
    #expect(plan.buildArguments == nil)
    #expect(
        plan.launchArguments(executable: FilePath("/store/NucleusMacSample"))
            == ["/store/NucleusMacSample"])
}

@Test func macOSRunRejectsAnAppTheGraphDoesNotBuild() {
    #expect(throws: (any Error).self) { try MacOSRun.parse(["compositor"]) }
}

@Test func macOSRunStaysInTheInvokingAccount() throws {
    // The app needs this login session's window server; the child build is
    // what crosses to the builder.
    let command = try MacOSRun.parse(["mac-sample"])
    #expect(!command.requiresBuilderIdentity)
    #expect(!command.requiresExecutionAdmission)
    #expect(!command.recordsRun)
}

@Test func macOSRunFindsTheExecutableTheBuildTaskDeclares() throws {
    let executable = FilePath("/store/swiftpm/.collider/products/NucleusMacSample")
    var builder = TaskBuilder(
        id: CoreTaskIDs.macSample, component: ComponentID(rawValue: "core"))
    _ = try builder.output(
        CoreColliderRecipe.macSampleExecutable, path: executable, validation: .regularFile)
    let component = try ComponentDefinition(
        descriptor: CoreColliderRecipe.descriptor,
        tasks: [builder.build()],
        entrypoints: [])
    let catalog = ComponentCatalog(components: [component], publicEntrypoints: [])
    let plan = MacOSRunPlan(app: .macSample, build: false, appArguments: [])
    #expect(try plan.executable(in: catalog) == executable)
    #expect(
        throws: (any Error).self,
        "a catalog without the build task has nothing to launch"
    ) {
        try plan.executable(in: ComponentCatalog(components: [], publicEntrypoints: []))
    }
}
#endif
