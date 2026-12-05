import ColliderCore
import ColliderPersistence
import Foundation
import SystemPackage

/// Coordinates exported only after the complete cohort is stored. No producer
/// path or mutable generation link is used to resolve qualification inputs.
package struct LinuxNativePackageStoredReference: Codable, Equatable, Sendable {
    package let family: LinuxDistributionFamily
    package let package: LinuxNativePackageName?
    package let artifact: ProductArtifactID
    package let provenance: ProductArtifactProvenanceID

    package init(
        family: LinuxDistributionFamily, package: LinuxNativePackageName?,
        artifact: ProductArtifactID, provenance: ProductArtifactProvenanceID
    ) {
        self.family = family
        self.package = package
        self.artifact = artifact
        self.provenance = provenance
    }
}

package struct LinuxNativePackageProductStoreReceipt: Codable, Equatable, Sendable {
    package let architecture: PlatformArchitecture
    package let packageGeneration: String
    package let references: [LinuxNativePackageStoredReference]

    package init(
        architecture: PlatformArchitecture, packageGeneration: String,
        references: [LinuxNativePackageStoredReference]
    ) {
        self.architecture = architecture
        self.packageGeneration = packageGeneration
        self.references = references
    }

    package var products: [ProductArtifactID] {
        references.map(\.artifact).sorted { $0.rawValue.hexadecimal < $1.rawValue.hexadecimal }
    }

    package func resolve(
        family: LinuxDistributionFamily, architecture: PlatformArchitecture,
        store: LocalProductArtifactStore
    ) throws -> LinuxNativePackageStoredCohort {
        guard self.architecture == architecture,
            references.count == LinuxDistributionFamily.allCases.count
                * (LinuxNativePackageName.allCases.count + 1),
            Set(products).count == products.count
        else {
            throw LinuxNativePackageStoreFailure(
                "receipt is incomplete or has the wrong architecture")
        }
        for family in LinuxDistributionFamily.allCases {
            let members = references.filter { $0.family == family }
            guard members.count == LinuxNativePackageName.allCases.count + 1,
                members.filter({ $0.package == nil }).count == 1,
                Set(members.compactMap(\.package)) == Set(LinuxNativePackageName.allCases)
            else {
                throw LinuxNativePackageStoreFailure(
                    "receipt has missing or duplicate family members")
            }
        }
        let members = references.filter { $0.family == family }
        let cohortReference = members.first { $0.package == nil }!
        let cohort = try store.validatedArtifact(
            cohortReference.artifact, provenance: cohortReference.provenance)
        let manifest: LinuxNativePackageCohortManifest = try decodeStoredJSON(
            cohort.payloadRoot.appending("cohort.json"))
        let products: [LinuxNativePackageCohortPublication.Product] = try decodeStoredJSON(
            cohort.payloadRoot.appending("products.json"))
        guard manifest.family == family, manifest.architecture == architecture,
            cohort.envelope.manifest.artifactTarget
                == ArtifactTarget(
                    operatingSystem: .linux, architecture: architecture, abi: "glibc"),
            cohort.envelope.manifest.semanticBuildArguments.contains("family=\(family.rawValue)"),
            cohort.envelope.manifest.semanticBuildArguments.contains(
                "cohort=\(manifest.canonicalVersion)"),
            manifest.packages.count == LinuxNativePackageName.allCases.count,
            Set(manifest.packages.map(\.name)) == Set(LinuxNativePackageName.allCases),
            products.count == manifest.packages.count,
            Set(products.compactMap(\.package)) == Set(LinuxNativePackageName.allCases)
        else { throw LinuxNativePackageStoreFailure("stored cohort does not match its receipt") }
        var packages: [StoredProductArtifact] = []
        for package in manifest.packages {
            let reference = members.first { $0.package == package.name }!
            let product = products.first { $0.package == package.name }!
            let stored = try store.validatedArtifact(
                reference.artifact, provenance: reference.provenance)
            let expectedEnvelope: ProductArtifactEnvelope = try decodeStoredJSON(
                cohort.payloadRoot.appending(
                    "manifests/\(package.name.rawValue)-\(family.rawValue).product.json"))
            let storedPackage: LinuxNativePackageManifest = try decodeStoredJSON(
                stored.payloadRoot.appending("package.json"))
            guard product.family == family, product.productArtifact == reference.artifact,
                product.archiveDigest == stored.envelope.manifest.archiveDigest,
                stored.envelope == expectedEnvelope,
                stored.envelope.provenanceIdentity == cohort.envelope.provenanceIdentity,
                stored.envelope.manifest.sourceClosure == cohort.envelope.manifest.sourceClosure,
                stored.envelope.manifest.artifactTarget == cohort.envelope.manifest.artifactTarget,
                storedPackage == package, package.family == family,
                package.version
                    == LinuxNativePackageCohortContract.packageVersion(
                        canonicalVersion: manifest.canonicalVersion, family: family)
            else {
                throw LinuxNativePackageStoreFailure(
                    "stored package does not match its cohort: \(package.name.rawValue)")
            }
            packages.append(stored)
        }
        return LinuxNativePackageStoredCohort(
            reference: cohortReference, artifact: cohort, manifest: manifest,
            packageReferences: manifest.packages.map { package in
                members.first { $0.package == package.name }!
            },
            packages: packages)
    }
}

package struct LinuxNativePackageStoredCohort: Sendable {
    package let reference: LinuxNativePackageStoredReference
    package let artifact: StoredProductArtifact
    package let manifest: LinuxNativePackageCohortManifest
    package let packageReferences: [LinuxNativePackageStoredReference]
    /// Ordered identically to manifest.packages.
    package let packages: [StoredProductArtifact]
}

private func decodeStoredJSON<T: Decodable>(_ path: FilePath) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: URL(fileURLWithPath: path.string)))
}

private struct LinuxNativePackageStoreFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = "native package store resolution failed: \(message)" }
}
