import WaylandServer
import WaylandServerDispatch

/// Independently removable output-global registration plus the live resources
/// that continue to outlive global withdrawal. This keeps hotplug lifetime state
/// separate from the output's advertised value snapshot.
@MainActor
@safe final class OutputGlobalState {
    private var global: BitmeadowWaylandRouter.GlobalHandle?
    private(set) var resources: [WaylandResourceHandle<WlOutputServer>] = []
    private var xdgOutputs = WeakObjectList<XdgOutput>()
    private var colorOutputs = WeakObjectList<WpColorManagementOutput>()

    /// Whether the output's global is still advertised.
    var isAdvertised: Bool { global != nil }

    func install(_ global: BitmeadowWaylandRouter.GlobalHandle?) -> Bool {
        self.global = global
        return global != nil
    }

    func withdraw() {
        global?.remove()
        global = nil
    }

    func addResource(_ resource: WaylandResourceHandle<WlOutputServer>) {
        resources.append(resource)
    }

    func removeResource(_ resource: WaylandResourceHandle<WlOutputServer>) {
        resources.removeAll { $0.identifiesSameObject(as: resource) }
    }

    func resources(
        forClient client: WaylandClientID?
    ) -> [WaylandResourceHandle<WlOutputServer>] {
        resources.filter {
            $0.clientID == client
        }
    }

    func registerXdgOutput(_ output: XdgOutput) {
        xdgOutputs.append(output)
    }

    func liveXdgOutputs() -> [XdgOutput] {
        xdgOutputs.liveValues()
    }

    func registerColorOutput(_ output: WpColorManagementOutput) {
        colorOutputs.append(output)
    }

    func liveColorOutputs() -> [WpColorManagementOutput] {
        colorOutputs.liveValues()
    }
}
