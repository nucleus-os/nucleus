#if os(macOS)
package import NucleusApp
internal import NucleusMacPresentation

/// Product assembly owns the device and the matching text and image integrations.
@MainActor
package enum MacApplicationAssembly {
    package static func makeHost() -> (any PlatformAppHost)? {
        let wakeSink = MacRenderWakeSink()
        guard let services = MacApplicationServices(wakeSink: wakeSink) else { return nil }
        let host = NucleusMacHost(services: services)
        wakeSink.attach(host)
        return host
    }
}
#endif
