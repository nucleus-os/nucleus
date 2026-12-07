import ColliderCore
import NativeBuilderColliderRecipe

package enum ReleaseGateEntrypoints {
    package static let test = ComponentEntrypointID(rawValue: "test.release-gate")
}

package enum ReleaseGateTaskIDs {
    package static let stress = TaskID(rawValue: "test.release-gate.stress")

    /// The release stress suites, run by one `swift test`: each is a filter of
    /// the root package's tests, which every invocation compiles whole, so
    /// separate invocations would repeat that build's planning and checking
    /// once per suite to run seconds of tests.
    fileprivate static let suites = [
        "NucleusFoundationPublicationStressTests",
        "NucleusFoundationLifecycleStressTests",
        "NucleusTextEditorStressTests",
        "NucleusCollectionStressTests",
        "NucleusPlatformTransportStressTests",
        "NucleusCompositorTransitionStressTests",
    ]
}

public enum ReleaseGateColliderRecipe: ColliderComponent {
    public static let descriptor = ComponentDescriptor(
        id: ComponentID(rawValue: "release-gate"),
        canonicalName: "release-gate",
        directoryName: "integration-tests")

    public static func makeComponent(
        in context: RecipeContext
    ) throws -> ComponentDefinition {
        let native = try context.configuration(
            NativeBuilderGraphConfiguration.self,
            for: NativeBuilderColliderRecipe.descriptor.id)
        let swiftPM = try context.swiftPM(
            .linux(NativeLinuxTarget.builder.architecture, configuration: .release))
        let targetArtifacts = try native.artifacts(
            for: NativeLinuxTarget.builder)
        let requirement = swiftPM.testProduct(
            package: "nucleus",
            testProduct: "NucleusLinuxPlatformPackageTests",
            packageRoot: context.repositoryRoot,
            environment: context.environment,
            compilationArtifacts: targetArtifacts,
            options: SwiftTestOptions(filters: ReleaseGateTaskIDs.suites))
        var builder = TaskBuilder(id: ReleaseGateTaskIDs.stress, component: descriptor.id)
        builder.consume(targetArtifacts)
        let tasks = [
            builder.build(
                swiftTests: [requirement],
                inputs: [swiftPM.identityInput],
                locks: [.checkout("test-release-gate")])
        ]
        return try ComponentDefinition(
            descriptor: descriptor,
            tasks: tasks,
            entrypoints: [
                ComponentEntrypoint(
                    id: ReleaseGateEntrypoints.test,
                    roots: Set(tasks.map(\.id)))
            ])
    }
}
