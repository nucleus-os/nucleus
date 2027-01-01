#if os(macOS)
internal import ApplePresentation
package import BitmeadowApp

/// Product assembly owns the device and the matching text and image integrations.
@MainActor
package enum MacApplicationAssembly {
    package static func makeHost() -> (any PlatformAppHost)? {
        guard let services = AppleApplicationServices() else { return nil }
        return BitmeadowMacHost(services: services)
    }
}
#endif
