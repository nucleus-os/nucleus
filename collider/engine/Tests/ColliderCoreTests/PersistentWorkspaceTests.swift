import ColliderCore
import SystemPackage
import Testing

private struct PersistentWorkspaceFixtureAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        func encode(into encoder: inout IdentityEncoder) {
            encoder.append("fixture")
        }
    }

    static let kind: ActionKind = "fixture.persistent-workspace"

    let identity = Identity()
    let requirements: ActionRequirements

    func execute(in _: ActionContext) async throws {}
}

private func fixtureWorkspace(
    key: String = "build-output",
    target: ArtifactTarget = .linuxX86_64,
    role: String = "build",
    capacityBytes: UInt64 = 100 * 1_024 * 1_024 * 1_024
) -> PersistentWorkspaceDeclaration {
    PersistentWorkspaceDeclaration(
        identity: PersistentWorkspaceIdentity(
            key: key,
            artifactTarget: target,
            role: role),
        capacityBytes: capacityBytes)
}

private let fixtureWorkspaceRoot = FilePath("/store/workspaces")

private func fixtureWorkspaceEffect(
    workspace: PersistentWorkspaceDeclaration = fixtureWorkspace()
) -> ActionPersistentWorkspaceEffect {
    ActionPersistentWorkspaceEffect(
        workspace: workspace,
        directory: workspace.directory(in: fixtureWorkspaceRoot))
}

@Test func persistentWorkspaceDeclarationIsAcceptedAsASeparateActionEffect() throws {
    let effect = fixtureWorkspaceEffect()
    let action = try AnyColliderAction(
        PersistentWorkspaceFixtureAction(
            requirements: ActionRequirements(
                persistentWorkspaceEffects: [effect],
                executionPlatform: .linuxX86_64Native,
                artifactTarget: .linuxX86_64)))

    #expect(action.requirements.effects.isEmpty)
    #expect(action.requirements.persistentWorkspaceEffects == [effect])
}

@Test(arguments: ["", "/host/path", "Uppercase", ".hidden"])
func persistentWorkspaceRejectsInvalidLogicalKeys(_ key: String) {
    #expect(throws: ActionDeclarationFailure.self) {
        _ = try AnyColliderAction(
            PersistentWorkspaceFixtureAction(
                requirements: ActionRequirements(
                    persistentWorkspaceEffects: [
                        fixtureWorkspaceEffect(
                            workspace: fixtureWorkspace(key: key))
                    ],
                    executionPlatform: .linuxX86_64Native,
                    artifactTarget: .linuxX86_64)))
    }
}

@Test func persistentWorkspaceRejectsInvalidCapacity() {
    let declarations = [
        fixtureWorkspace(capacityBytes: 0)
    ]

    for workspace in declarations {
        #expect(throws: ActionDeclarationFailure.self) {
            _ = try AnyColliderAction(
                PersistentWorkspaceFixtureAction(
                    requirements: ActionRequirements(
                        persistentWorkspaceEffects: [
                            fixtureWorkspaceEffect(workspace: workspace)
                        ],
                        executionPlatform: .linuxX86_64Native,
                        artifactTarget: .linuxX86_64)))
        }
    }
}

@Test func persistentWorkspaceRejectsATargetMismatch() {
    #expect(throws: ActionDeclarationFailure.self) {
        _ = try AnyColliderAction(
            PersistentWorkspaceFixtureAction(
                requirements: ActionRequirements(
                    persistentWorkspaceEffects: [fixtureWorkspaceEffect()],
                    executionPlatform: .linuxX86_64Native,
                    artifactTarget: ArtifactTarget(
                        operatingSystem: .linux, architecture: .x86_64, abi: "musl"))))
    }
}

@Test func persistentWorkspaceRejectsADuplicate() {
    #expect(throws: ActionDeclarationFailure.self) {
        let effect = fixtureWorkspaceEffect()
        _ = try AnyColliderAction(
            PersistentWorkspaceFixtureAction(
                requirements: ActionRequirements(
                    persistentWorkspaceEffects: [effect, effect],
                    executionPlatform: .linuxX86_64Native,
                    artifactTarget: .linuxX86_64)))
    }
}

private func fixtureCommand(
    workspace: PersistentWorkspaceDeclaration = fixtureWorkspace(),
    inputs: [FilePath] = [],
    outputs: [FilePath] = []
) -> LinuxCommand {
    LinuxCommand(
        artifactTarget: .linuxX86_64,
        environmentRecord: "/fixture/host-environment",
        executable: .named("true"),
        arguments: [],
        workingDirectory: "/fixture",
        environment: [:],
        inputs: inputs,
        outputs: outputs,
        workspaces: [LinuxCommandWorkspace(workspace, in: fixtureWorkspaceRoot)])
}

@Test func workspaceCapacityDoesNotAffectLinuxCommandIdentity() {
    func identity(capacityBytes: UInt64) -> [UInt8] {
        var encoder = IdentityEncoder()
        LinuxCommandIdentity(
            fixtureCommand(workspace: fixtureWorkspace(capacityBytes: capacityBytes))
        ).encode(into: &encoder)
        return encoder.bytes
    }

    #expect(identity(capacityBytes: 100) == identity(capacityBytes: 200))
}

@Test func linuxCommandRequirementsDeclareInputsOutputsAndWorkspaces() {
    let workspace = fixtureWorkspace()
    let input = FilePath("/fixture/source")
    let output = FilePath("/fixture/artifact")
    let requirements = fixtureCommand(
        workspace: workspace, inputs: [input], outputs: [output]
    ).requirements

    #expect(requirements.effects.contains(ActionEffect(.read, scope: .input(input))))
    #expect(requirements.effects.contains(ActionEffect(.readWrite, scope: .output(output))))
    #expect(
        requirements.effects.contains(
            ActionEffect(.read, scope: .input("/fixture/host-environment"))))
    #expect(
        requirements.persistentWorkspaceEffects == [fixtureWorkspaceEffect(workspace: workspace)])
}

@Test func linuxCommandPreparesItsOutputAndWorkspaceDirectories() {
    let workspace = fixtureWorkspace()
    let command = fixtureCommand(workspace: workspace, outputs: ["/fixture/artifact"])

    #expect(
        command.preparedDirectories == [
            "/fixture/artifact", workspace.directory(in: fixtureWorkspaceRoot),
        ])
}
