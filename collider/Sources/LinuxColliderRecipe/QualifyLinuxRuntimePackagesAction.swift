import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import ShellColliderRecipe
import SystemPackage

package struct QualifyLinuxRuntimePackagesAction: ColliderAction {
    package struct Identity: ColliderActionIdentity {
        let pipeline: OCIExecutionPipelineIdentity

        package func encode(into encoder: inout IdentityEncoder) {
            encoder.append(nested: pipeline)
        }
    }

    package static let kind: ActionKind = "linux.qualify-runtime-packages"

    private let architecture: PlatformArchitecture
    private let productStoreRoot: FilePath
    private let productStoreReceipt: FilePath
    private let qualificationRoot: FilePath
    private let pipeline: OCIExecutionPipeline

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
        guard case .oci(let assemblerOCI) = assemblerSwiftPM.context.execution else {
            throw LinuxNativePackageExecutionFailure.requiresOCI
        }
        // Every path this execution names is the path the container sees.
        let containerPath = placement.executionPath
        // Qualification inherits no source, dependency-cache, compiler-workspace,
        // or SwiftPM-overlay mounts from the tool's build invocation.
        var mounts: [OCIMount] = []
        try appendQualificationMount(
            OCIMount(
                source: assemblerSwiftPM.productsDirectory,
                target: containerPath(assemblerSwiftPM.productsDirectory),
                access: .readOnly),
            to: &mounts)
        try appendQualificationMount(
            OCIMount(
                source: productStoreRoot,
                target: containerPath(productStoreRoot),
                access: .readOnly),
            to: &mounts)
        try appendQualificationMount(
            OCIMount(
                source: productStoreReceipt.removingLastComponent(),
                target: containerPath(productStoreReceipt.removingLastComponent()),
                access: .readOnly),
            to: &mounts)
        try appendQualificationMount(
            OCIMount(
                source: nativeBuilderIdentityMountRoot(assemblerOCI.imageID),
                target: containerPath(nativeBuilderIdentityMountRoot(assemblerOCI.imageID)),
                access: .readOnly),
            to: &mounts)
        try appendQualificationMount(
            OCIMount(
                boundedExport: qualificationRoot,
                target: containerPath(qualificationRoot)),
            to: &mounts)

        let containerEnvironment = [
            "HOME": "/tmp",
            "PATH":
                "/opt/swift/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "LD_LIBRARY_PATH": "/opt/swift/usr/lib/swift/linux:/opt/swift-compat/arm64",
        ]
        let qualifier = assemblerSwiftPM.executable(
            "nucleus-linux-package-qualifier")
        let assembler = assemblerSwiftPM.executable("nucleus-linux-assembler")
        let artifactTarget = ArtifactTarget(
            operatingSystem: .linux,
            architecture: architecture,
            abi: "glibc")
        pipeline = try OCIExecutionPipeline(
            LinuxDistributionFamily.allCases.map { family in
                OCIExecution(
                    executionPlatform: .linuxARM64OCI,
                    artifactTarget: artifactTarget,
                    imageID: assemblerOCI.imageID,
                    hostname:
                        "nucleus-package-qualification-\(architecture.rawValue)-"
                        + family.rawValue,
                    workingDirectory: containerPath(qualificationRoot),
                    hostWorkingDirectory: qualificationRoot,
                    mounts: mounts,
                    userPolicy: OCIUserPolicy(userID: 0, groupID: 0),
                    capabilityPolicy: .dropAll,
                    privilegePolicy: .prohibitAcquisition,
                    processFilesystemPolicy: .writableRoot,
                    resourceLimits: OCIResourceLimits(
                        cpuCount: 4,
                        memoryBytes: 8 * 1_024 * 1_024 * 1_024,
                        processCount: 4_096),
                    containerEnvironment: containerEnvironment,
                    command: assemblerOCI.commandPrefix + [
                        containerPath(qualifier),
                        family.rawValue,
                        architecture.rawValue,
                        containerPath(productStoreRoot),
                        containerPath(productStoreReceipt),
                        containerPath(qualificationRoot),
                        containerPath(assembler),
                        containerPath(assemblerOCI.imageID),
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
                    && report.lifecycleInvocations >= 6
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
    _ mount: OCIMount,
    to mounts: inout [OCIMount]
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
