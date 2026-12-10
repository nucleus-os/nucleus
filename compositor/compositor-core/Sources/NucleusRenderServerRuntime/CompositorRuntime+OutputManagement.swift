import NucleusCompositorWaylandRuntime

// A display configuration that arrived over the wire applies through the
// output topology owner, which validates it against every connected output
// and applies it atomically: placement and scale in place, enabling and
// disabling through the backend.

extension CompositorRuntime: OutputManagementDelegate {
    func outputConfigurationRejection(
        _ requests: [OutputConfigurationRequest]
    ) -> OutputConfigurationRejection? {
        outputTopology.rejection(requests)
    }

    func applyOutputConfiguration(
        _ requests: [OutputConfigurationRequest]
    ) -> Bool {
        outputTopology.apply(requests)
    }
}
