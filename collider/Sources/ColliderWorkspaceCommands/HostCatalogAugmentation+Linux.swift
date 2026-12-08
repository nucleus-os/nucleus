extension ComponentRegistry {
    package var defaultHostCatalogAugmentation: HostCatalogAugmentation {
        #if os(Linux)
        .linux()
        #else
        .none
        #endif
    }
}
