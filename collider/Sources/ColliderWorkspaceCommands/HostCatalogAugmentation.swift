import ShellColliderRecipe

/// What a catalog adds for the host it is planned on. Linux operations, such
/// as the Tracy receivers, exist only on Linux; a development runtime exists
/// only in the catalog `collider run` builds.
package struct HostCatalogAugmentation: Sendable {
    package let exposesLinuxOperations: Bool
    package let developmentRuntime: ShellDevelopmentRuntimeConfiguration?

    package static let none = HostCatalogAugmentation(
        exposesLinuxOperations: false,
        developmentRuntime: nil)

    package static func linux(
        developmentRuntime: ShellDevelopmentRuntimeConfiguration? = nil
    ) -> HostCatalogAugmentation {
        HostCatalogAugmentation(
            exposesLinuxOperations: true,
            developmentRuntime: developmentRuntime)
    }
}
