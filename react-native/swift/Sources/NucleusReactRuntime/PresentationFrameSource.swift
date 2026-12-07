import NucleusAppHostProtocols
import NucleusDiagnostics
import NucleusReactRuntimeCxx

extension RuntimeHost {
    package func setPresentationFrameSource(_ source: any NucleusPresentationFrameSource) {
        // The runtime makes and cancels its frame requests on the main actor,
        // whatever thread raised the demand, so this is the explicit actor
        // boundary for the C++ callback seam.
        setAnimationFrameScheduler(
            request: { [weak self, weak source] in
                MainActor.assumeIsolated {
                    guard let self, let source else { return false }
                    do {
                        try source.requestPresentationFrame { [weak self] timestampNanoseconds in
                            self?.deliverAnimationFrame(timestampNanoseconds: timestampNanoseconds)
                        }
                        return true
                    } catch {
                        NucleusLogger(subsystem: "react-runtime").error(
                            "presentation frame request failed: \(error)")
                        return false
                    }
                }
            },
            cancel: { [weak source] in
                MainActor.assumeIsolated {
                    source?.cancelPresentationFrame()
                }
            })
    }
}
