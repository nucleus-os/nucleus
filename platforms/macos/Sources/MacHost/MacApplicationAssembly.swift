#if os(macOS)
internal import MacPresentation
package import NucleusApp

/// Product assembly owns the device and the matching text and image integrations.
@MainActor
package enum MacApplicationAssembly {
    package static func makeHost() -> (any PlatformAppHost)? {
        guard let services = MacApplicationServices() else { return nil }
        return NucleusMacHost(services: services)
    }
}
#endif
