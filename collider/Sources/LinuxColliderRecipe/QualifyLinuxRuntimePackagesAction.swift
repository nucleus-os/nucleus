import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import ShellColliderRecipe
import SystemPackage

package struct QualifyLinuxRuntimePackagesAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let pipeline: SandboxExecutionPipelineIdentity

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: pipeline)
        }
    }

    package static let kind: ActionKind = "linux.qualify-runtime-packages"

    private let architecture: PlatformArchitecture
    private let productStoreRoot: FilePath
    private let productStoreReceipt: FilePath
    private let qualificationRoot: FilePath
    private let pipeline: SandboxExecutionPipeline

    package init(
        architecture: PlatformArchitecture,
        productStoreRoot: FilePath,
        productStoreReceipt: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        qualificationRoot: FilePath,
        placement: IdentityPathMap,
        environment: [String: String]
    ) throws {
        self.architecture = architecture
        self.productStoreRoot = productStoreRoot
        self.productStoreReceipt = productStoreReceipt
        self.qualificationRoot = qualificationRoot
        guard case .sandbox(let assemblerSandbox) = assemblerSwiftPM.context.execution else {
            throw LinuxNativePackageExecutionFailure.requiresSandbox
        }
        // Every path this execution names is the path the container sees.
        let sandboxPath = placement.executionPath
        // Qualification inherits no source, dependency-cache, compiler-workspace,
        // or SwiftPM-overlay mounts from the tool's build invocation.
        var mounts: [SandboxMount] = []
        try appendQualificationMount(
            SandboxMount(
                source: assemblerSwiftPM.productsDirectory,
                target: sandboxPath(assemblerSwiftPM.productsDirectory),
                access: .readOnly),
            to: &mounts)
        try appendQualificationMount(
            SandboxMount(
                source: productStoreRoot,
                target: sandboxPath(productStoreRoot),
                access: .readOnly),
            to: &mounts)
        try appendQualificationMount(
            SandboxMount(
                source: productStoreReceipt.removingLastComponent(),
                target: sandboxPath(productStoreReceipt.removingLastComponent()),
                access: .readOnly),
            to: &mounts)
        try appendQualificationMount(
            SandboxMount(
                source: sandboxIdentityMountRoot(assemblerSandbox.environmentRecordPath),
                target: sandboxPath(
                    sandboxIdentityMountRoot(assemblerSandbox.environmentRecordPath)),
                access: .readOnly),
            to: &mounts)
        try appendQualificationMount(
            SandboxMount(
                boundedExport: qualificationRoot,
                target: sandboxPath(qualificationRoot)),
            to: &mounts)

        let sandboxEnvironment = [
            "HOME": "/tmp",
            "PATH":
                "/opt/swift/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux",
        ]
        let qualifier = assemblerSwiftPM.executable(
            "nucleus-linux-package-qualifier")
        let assembler = assemblerSwiftPM.executable("nucleus-linux-assembler")
        let artifactTarget = ArtifactTarget(
            operatingSystem: .linux,
            architecture: architecture,
            abi: "glibc")
        pipeline = try SandboxExecutionPipeline(
            LinuxDistributionFamily.allCases.map { family in
                SandboxExecution(
                    executionPlatform: .linuxBuild,
                    artifactTarget: artifactTarget,
                    environmentRecord: assemblerSandbox.environmentRecordPath,
                    hostname:
                        "nucleus-package-qualification-\(architecture.rawValue)-"
                        + family.rawValue,
                    workingDirectory: sandboxPath(qualificationRoot),
                    hostWorkingDirectory: qualificationRoot,
                    mounts: mounts,
                    userPolicy: SandboxUserPolicy(userID: 0, groupID: 0),
                    capabilityPolicy: .dropAll,
                    privilegePolicy: .prohibitAcquisition,
                    processFilesystemPolicy: .writableRoot,
                    resourceLimits: SandboxResourceLimits(
                        cpuCount: 4,
                        memoryBytes: 8 * 1_024 * 1_024 * 1_024,
                        processCount: 4_096),
                    sandboxEnvironment: sandboxEnvironment,
                    command: assemblerSandbox.commandPrefix + [
                        sandboxPath(qualifier),
                        family.rawValue,
                        architecture.rawValue,
                        sandboxPath(productStoreRoot),
                        sandboxPath(productStoreReceipt),
                        sandboxPath(qualificationRoot),
                        sandboxPath(assembler),
                        sandboxPath(assemblerSandbox.environmentRecordPath),
                    ],
                    environment: environment,
                    output: .logged)
            })
    }

    package var identity: Identity { Identity(pipeline: pipeline.identity) }
    package var requirements: ActionRequirements { pipeline.requirements }
    package var environment: [String: String] { pipeline.environment }

    package func execute(in context: ActionContext) async throws {
        try context.files.remove(qualificationRoot)
        try context.files.createDirectory(qualificationRoot)
        try await pipeline.execute(in: context)
    }

    package func validateOutputs(using files: ActionFileSystem) throws {
        let receipt: LinuxNativePackageProductStoreReceipt = try decodeQualificationJSON(
            files.read(productStoreReceipt))
        let store = LocalProductArtifactStore(root: productStoreRoot)
        let reports: [LinuxNativePackageLifecycleQualificationReport] =
            try LinuxDistributionFamily.allCases.map { family in
                try decodeQualificationJSON(
                    files.read(
                        qualificationRoot.appending("\(family.rawValue).json")))
            }
        guard reports.map(\.family) == LinuxDistributionFamily.allCases,
            reports.allSatisfy({ report in
                report.architecture == architecture
                    && report.operations == [
                        "install-old", "upgrade-new", "downgrade-old",
                        "remove-old", "reinstall-new", "remove-new",
                    ]
            })
        else {
            throw LinuxNativePackageQualificationFailure(
                "lifecycle qualification is incomplete")
        }
        for report in reports {
            let production = try receipt.resolve(
                family: report.family, architecture: architecture, store: store)
            guard report.productionCohort == production.reference,
                report.productionPackages == production.packageReferences,
                report.fixtureArtifacts.count == LinuxNativePackageName.allCases.count * 2
            else {
                throw LinuxNativePackageQualificationFailure(
                    "qualification refers to a substituted production cohort")
            }
        }
    }

}

private func appendQualificationMount(
    _ mount: SandboxMount,
    to mounts: inout [SandboxMount]
) throws {
    if let existing = mounts.first(where: { $0.target == mount.target }) {
        guard existing == mount else {
            throw LinuxNativePackageExecutionFailure.conflictingMount(mount.target)
        }
        return
    }
    mounts.append(mount)
}

private func decodeQualificationJSON<T: Decodable>(_ bytes: [UInt8]) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(bytes))
}

private struct LinuxNativePackageQualificationFailure: Error,
    CustomStringConvertible, Sendable
{
    let description: String

    init(_ description: String) {
        self.description =
            "Linux native package qualification failed: \(description)"
    }
}
