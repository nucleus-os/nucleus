import ColliderCore

package struct LinuxNativePackageCohortPublication: Codable, Equatable, Sendable {
    package struct Product: Codable, Equatable, Sendable {
        package let family: LinuxDistributionFamily
        package let package: LinuxNativePackageName?
        package let archive: String
        package let archiveDigest: ArtifactDigest
        package let productArtifact: ProductArtifactID

        package init(
            family: LinuxDistributionFamily, package: LinuxNativePackageName?,
            archive: String, archiveDigest: ArtifactDigest, productArtifact: ProductArtifactID
        ) {
            self.family = family
            self.package = package
            self.archive = archive
            self.archiveDigest = archiveDigest
            self.productArtifact = productArtifact
        }
    }

    package let architecture: PlatformArchitecture
    package let products: [Product]

    package init(architecture: PlatformArchitecture, products: [Product]) {
        self.architecture = architecture
        self.products = products
    }
}
