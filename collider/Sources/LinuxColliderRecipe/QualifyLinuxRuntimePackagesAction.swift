import ColliderCore
import ColliderPersistence
import Foundation
import LinuxPackageAssembly
import LinuxPackageContracts
import ShellColliderRecipe
import SystemPackage

package struct QualifyLinuxRuntimePackagesAction: ColliderAction {
    package static let kind: ActionKind = "linux.qualify-runtime-packages"

    private let architecture: PlatformArchitecture
    private let productStoreRoot: FilePath
    private let productStoreReceipt: FilePath
    private let qualificationRoot: FilePath
    private let pipeline: LinuxCommandPipeline

    package init(
        architecture: PlatformArchitecture,
        productStoreRoot: FilePath,
        productStoreReceipt: FilePath,
        assemblerSwiftPM: SwiftPMInvocation,
        qualificationRoot: FilePath,
        environmentRecord: FilePath,
        environment: [String: String]
    ) throws {
        self.architecture = architecture
        self.productStoreRoot = productStoreRoot
        self.productStoreReceipt = productStoreReceipt
        self.qualificationRoot = qualificationRoot
        let assembler = assemblerSwiftPM.executable("nucleus-linux-assembler")
        pipeline = try LinuxCommandPipeline(
            LinuxDistributionFamily.allCases.map { family in
                linuxAssemblerCommand(
                    assemblerSwiftPM,
                    product: "nucleus-linux-package-qualifier",
                    arguments: [
                        family.rawValue,
                        architecture.rawValue,
                        productStoreRoot.string,
                        productStoreReceipt.string,
                        qualificationRoot.string,
                        assembler.string,
                        environmentRecord.string,
                    ],
                    architecture: architecture,
                    workingDirectory: qualificationRoot,
                    environmentRecord: environmentRecord,
                    environment: environment,
                    inputs: [productStoreRoot, productStoreReceipt.removingLastComponent()],
                    outputs: [qualificationRoot],
                    additions: ["HOME": "/tmp"])
            })
    }

    package var identity: LinuxCommandPipeline.Identity { pipeline.identity }
    package var requirements: ActionRequirements { pipeline.requirements }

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
