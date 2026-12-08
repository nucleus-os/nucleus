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

private func fixtureWorkspaceEffect(
    workspace: PersistentWorkspaceDeclaration = fixtureWorkspace(),
    target: String = "/build",
    access: SandboxPersistentWorkspaceMount.Access = .readWrite
) -> ActionPersistentWorkspaceEffect {
    ActionPersistentWorkspaceEffect(
        workspace: workspace,
        target: target,
        access: access)
}

@Test func persistentWorkspaceDeclarationIsAcceptedAsASeparateActionEffect() throws {
    let effect = fixtureWorkspaceEffect(access: .readOnly)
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

@Test func persistentWorkspaceRejectsTargetMismatchAndInvalidGuestPaths() {
    let effects = [
        fixtureWorkspaceEffect(target: "build"),
        fixtureWorkspaceEffect(target: "/build/../host"),
        fixtureWorkspaceEffect(target: "/"),
    ]
    for effect in effects {
        #expect(throws: ActionDeclarationFailure.self) {
            _ = try AnyColliderAction(
                PersistentWorkspaceFixtureAction(
                    requirements: ActionRequirements(
                        persistentWorkspaceEffects: [effect],
                        executionPlatform: .linuxX86_64Native,
                        artifactTarget: .linuxX86_64)))
        }
    }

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

@Test func persistentWorkspaceRejectsDuplicateAndOverlappingMounts() {
    #expect(throws: ActionDeclarationFailure.self) {
        let effect = fixtureWorkspaceEffect()
        _ = try AnyColliderAction(
            PersistentWorkspaceFixtureAction(
                requirements: ActionRequirements(
                    persistentWorkspaceEffects: [effect, effect],
                    executionPlatform: .linuxX86_64Native,
                    artifactTarget: .linuxX86_64)))
    }

    #expect(throws: ActionDeclarationFailure.self) {
        _ = try AnyColliderAction(
            PersistentWorkspaceFixtureAction(
                requirements: ActionRequirements(
                    persistentWorkspaceEffects: [
                        fixtureWorkspaceEffect(target: "/build"),
                        fixtureWorkspaceEffect(
                            workspace: fixtureWorkspace(key: "compiler-cache", role: "cache"),
                            target: "/build/cache"),
                    ],
                    executionPlatform: .linuxX86_64Native,
                    artifactTarget: .linuxX86_64)))
    }
}

@Test func persistentWorkspaceConfigurationDoesNotAffectSandboxActionIdentity() throws {
    func identity(capacityBytes: UInt64) throws -> [UInt8] {
        let execution = SandboxExecution(
            executionPlatform: .linuxX86_64Native,
            artifactTarget: .linuxX86_64,
            environmentRecord: FilePath("/fixture/image-id"),
            hostname: "fixture",
            workingDirectory: "/src",
            hostWorkingDirectory: FilePath("/fixture"),
            mounts: [],
            persistentWorkspaceMounts: [
                SandboxPersistentWorkspaceMount(
                    workspace: fixtureWorkspace(
                        capacityBytes: capacityBytes),
                    target: "/build",
                    access: .readWrite)
            ],
            userPolicy: .builder,
            capabilityPolicy: .dropAll,
            privilegePolicy: .prohibitAcquisition,
            processFilesystemPolicy: .standard,
            resourceLimits: .build,
            sandboxEnvironment: [:],
            command: ["true"],
            environment: [:],
            output: .logged)
        var encoder = IdentityEncoder()
        SandboxExecutionActionIdentity(execution).encode(into: &encoder)
        return encoder.bytes
    }

    #expect(
        try identity(capacityBytes: 100) == identity(capacityBytes: 200))
}

@Test func SandboxRequirementsDeclareEveryPersistentWorkspaceMount() {
    let workspace = fixtureWorkspace()
    let execution = SandboxExecution(
        executionPlatform: .linuxX86_64Native,
        artifactTarget: .linuxX86_64,
        environmentRecord: FilePath("/fixture/image-id"),
        hostname: "fixture",
        workingDirectory: "/src",
        hostWorkingDirectory: FilePath("/fixture"),
        mounts: [],
        persistentWorkspaceMounts: [
            SandboxPersistentWorkspaceMount(
                workspace: workspace,
                target: "/build",
                access: .readWrite)
        ],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        resourceLimits: .build,
        sandboxEnvironment: [:],
        command: ["true"],
        environment: [:],
        output: .logged)

    #expect(
        sandboxActionRequirements(execution: execution).persistentWorkspaceEffects
            == [fixtureWorkspaceEffect(workspace: workspace)])
}

@Test func SandboxRequirementsDistinguishInputsFromBoundedExports() {
    let input = FilePath("/fixture/source")
    let output = FilePath("/fixture/artifact")
    let execution = SandboxExecution(
        executionPlatform: .linuxX86_64Native,
        artifactTarget: .linuxX86_64,
        environmentRecord: FilePath("/fixture/image-id"),
        hostname: "fixture",
        workingDirectory: "/src",
        hostWorkingDirectory: FilePath("/fixture"),
        mounts: [
            SandboxMount(source: input, target: "/src", access: .readOnly),
            SandboxMount(boundedExport: output, target: "/export"),
        ],
        userPolicy: .builder,
        capabilityPolicy: .dropAll,
        privilegePolicy: .prohibitAcquisition,
        processFilesystemPolicy: .standard,
        resourceLimits: .build,
        sandboxEnvironment: [:],
        command: ["true"],
        environment: [:],
        output: .logged)

    let effects = sandboxActionRequirements(execution: execution).effects
    #expect(effects.contains(ActionEffect(.read, scope: .input(input))))
    #expect(effects.contains(ActionEffect(.readWrite, scope: .output(output))))
    #expect(!effects.contains(ActionEffect(.readWrite, scope: .scratch(output))))
}
