#if os(Linux)
import ColliderCore
import Foundation
import SystemPackage

/// Assembles the development runtime `collider run` launches into one build
/// output, replaced whole on every change. It is a build product, not an
/// installation: it keeps no generations, and a checkout's history is its
/// rollback.
struct AssembleDevelopmentRuntimeAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let products: FilePath
        let output: FilePath
        let sessionPackage: FilePath
        let buildMetadata: String
        let targetArchitecture: PlatformArchitecture

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: products)
            encoder.append(path: output)
            encoder.append(path: sessionPackage)
            encoder.append(buildMetadata)
            encoder.append(targetArchitecture.rawValue)
        }
    }

    static let kind: ActionKind = "shell.assemble-development-runtime"

    let products: FilePath
    let output: FilePath
    let sessionPackage: FilePath
    let buildMetadata: String
    let targetArchitecture: PlatformArchitecture
    let environment: [String: String]

    var identity: Identity {
        Identity(
            products: products,
            output: output,
            sessionPackage: sessionPackage,
            buildMetadata: buildMetadata,
            targetArchitecture: targetArchitecture)
    }

    private var candidate: FilePath {
        output.removingLastComponent().appending(".candidate-runtime")
    }

    private var relocationScratch: FilePath {
        output.removingLastComponent().appending(".relocation-runtime")
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "bash", executable: .named("bash"), role: .operational),
                ActionToolRequirement(
                    "patchelf", executable: .named("patchelf"), role: .semantic),
                ActionToolRequirement(
                    "readelf", executable: .named("readelf"), role: .semantic),
                ActionToolRequirement(
                    "llvm-strip", executable: .named("llvm-strip"), role: .semantic),
                ActionToolRequirement(
                    "systemd-analyze",
                    executable: .named("systemd-analyze"),
                    role: .operational),
            ],
            effects: [
                ActionEffect(.read, scope: .input(products)),
                ActionEffect(.read, scope: .checkout(sessionPackage)),
                ActionEffect(.read, scope: .unrestricted(FilePath("/"))),
                ActionEffect(
                    .readWrite,
                    scope: .unrestricted(FilePath("/tmp/nucleus-systemd-analyze"))),
                ActionEffect(.readWrite, scope: .output(output)),
                ActionEffect(.readWrite, scope: .scratch(candidate)),
                ActionEffect(.readWrite, scope: .scratch(relocationScratch)),
            ],
            executionPlatform: ExecutionPlatform(
                environment: .native,
                operatingSystem: .linux,
                architecture: targetArchitecture),
            artifactTarget: ArtifactTarget(
                operatingSystem: .linux,
                architecture: targetArchitecture,
                abi: "glibc"))
    }

    init(configuration: ShellDevelopmentRuntimeConfiguration) {
        products = configuration.swiftPM.productsDirectory
        output = configuration.runtime
        sessionPackage = configuration.sessionPackage
        buildMetadata = configuration.buildMetadata
        targetArchitecture = RunnerPlatform.current.architecture
        environment = configuration.environment
    }

    func execute(in context: ActionContext) async throws {
        try context.files.createDirectory(output.removingLastComponent())
        defer { try? context.files.remove(candidate) }
        // A development runtime resolves against the host it runs on, through
        // each artifact's own RUNPATH and the staged library root, so it is
        // assembled from no target sysroot.
        try await RuntimeAssembly(
            products: products,
            sessionPackage: sessionPackage,
            buildMetadata: buildMetadata,
            targetArchitecture: targetArchitecture,
            targetLibraryRoots: [],
            environment: environment
        ).assemble(
            into: candidate,
            relocationScratch: relocationScratch,
            context: context)
        try context.files.remove(output)
        try context.files.move(from: candidate, to: output)
    }
}
#endif
