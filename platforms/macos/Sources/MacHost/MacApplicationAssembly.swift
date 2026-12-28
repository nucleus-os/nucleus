#if os(macOS)
package import NucleusApp
package import MacPresentation

/// Product assembly owns the device and the matching text and image integrations.
@MainActor
package enum MacApplicationAssembly {
    /// `composer` draws the frames of its windows; without one, Graphite does.
    package static func makeHost(composer: WindowComposer? = nil) -> (any PlatformAppHost)? {
        let wakeSink = MacRenderWakeSink()
        guard let services = MacApplicationServices(wakeSink: wakeSink, composer: composer) else {
            return nil
        }
        let host = NucleusMacHost(services: services)
        wakeSink.attach(host)
        return host
    }
}
#endif
