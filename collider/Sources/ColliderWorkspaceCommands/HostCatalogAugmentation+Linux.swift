extension ComponentRegistry {
    package func defaultHostCatalogAugmentation() async throws -> HostCatalogAugmentation {
        #if os(Linux)
        return .linux(
            shellConfiguration: try await shellRuntimePublicationConfiguration(
                prefix: context.layout.developmentRuntimeCurrent,
                selection: RuntimeBuildSelection()))
        #else
        return .none
        #endif
    }
}
