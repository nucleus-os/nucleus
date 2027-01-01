import BitmeadowGraphics
// wl_output on the router. Advertises a compositor output through wl_output: on
// bind it sends geometry + mode, then (v2+) scale + done, then (v4+) name +
// description + done. This owner controls the advertised state.
//
// The output is the `OutputState` the output topology owner applies; every
// change replaces it whole and re-advertises it to each binding.

import CompositorServer
import RenderModel
import WaylandServer
import WaylandServerDispatch

/// Owner bound to each wl_output resource (Rule 9). Back-links to its WlOutput so
/// protocols that take a wl_output argument (layer-shell, xdg-output) resolve the
/// output's geometry from the resource. The binding retains its WlOutput snapshot
/// so a resource already handed to a client stays safe while the global is being
/// withdrawn. On destruction it drops the resource from the output's bound-resource
/// list so `wl_surface.enter`/`leave` never references a freed resource.
@MainActor
@safe final class WlOutputBinding {
    let output: WlOutput
    let resource: WaylandResourceHandle<WlOutputServer>
    init(
        resource: WaylandResourceHandle<WlOutputServer>,
        output: WlOutput
    ) {
        self.resource = resource
        self.output = output
    }
    isolated deinit {
        output.removeResource(resource)
    }
}

extension WaylandBorrowedObject where Interface == WlOutputServer {
    var output: WlOutput? {
        owner(as: WlOutputBinding.self)?.output
    }
}

@MainActor
@safe final class WlOutput {
    private(set) var state: OutputState
    private let globalState = OutputGlobalState()
    /// The output's image descriptions, as given and parametric, for the
    /// color state they describe.
    private var colorDescriptions:
        (
            color: OutputColorState, given: ImageDescriptionRecord,
            parametric: ImageDescriptionRecord
        )?

    /// The DisplayID this output advertises. Surfaces report their overlapping
    /// output set by this id; the router maps it back to bound wl_output resources.
    var outputId: UInt64 { state.id }

    /// Live wl_output resources bound by clients. `wl_surface.enter`/`leave`
    /// reference one of these for the surface's own client, so the list is kept in
    /// sync as clients bind (append in `bind`) and disconnect (removed by the
    /// binding's deinit).
    var resources: [WaylandResourceHandle<WlOutputServer>] {
        globalState.resources
    }

    func removeResource(_ resource: WaylandResourceHandle<WlOutputServer>) {
        globalState.removeResource(resource)
    }

    /// The bound wl_output resources belonging to one client (a client may bind the
    /// output more than once; `wl_surface.enter` is sent to each, as wlroots does).
    func resources(
        forClient client: WaylandClientID?
    ) -> [WaylandResourceHandle<WlOutputServer>] {
        globalState.resources(forClient: client)
    }

    /// The output's logical rect in compositor space in the wire's whole
    /// points: its position, and its size rounded up so a surface of that
    /// size covers every output pixel. Layer-shell arranges anchored surfaces
    /// against it; xdg-output advertises it.
    var logicalRect: WlRect {
        let rect = state.logicalRect
        let size = state.wholePointSize
        return WlRect(
            x: Int32(clamping: Int(rect.x.rounded())),
            y: Int32(clamping: Int(rect.y.rounded())),
            width: Int32(clamping: Int(size.width)),
            height: Int32(clamping: Int(size.height)))
    }

    /// The rect `client` is told: `logicalRect`, or for the X server the
    /// output's own in X pixels.
    func logicalRect(for client: WaylandClientID?) -> WlRect {
        guard xwayland.scale(for: client) != nil else { return logicalRect }
        let rect = state.logicalRect
        let pixels = xwayland.pixels(
            WindowRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
        return WlRect(
            x: Int32(clamping: pixels.x), y: Int32(clamping: pixels.y),
            width: Int32(clamping: pixels.width), height: Int32(clamping: pixels.height))
    }

    private let xwayland: XwaylandCoordinates

    init(state: OutputState, xwayland: XwaylandCoordinates = XwaylandCoordinates()) {
        self.state = state
        self.xwayland = xwayland
    }

    /// Tell the X server the output's rect again, as its units changed.
    func xwaylandScaleChanged() {
        guard let server = xwayland.client?.identity else { return }
        for xdg in globalState.liveXdgOutputs() where xdg.clientID == server {
            xdg.sendDescription(initial: false, descriptionChanged: false)
        }
        for resource in resources(forClient: server) {
            sendState(to: resource, initial: false, descriptionChanged: false)
        }
    }

    func installGlobal(_ handle: BitmeadowWaylandRouter.GlobalHandle?) -> Bool {
        globalState.install(handle)
    }

    func resourceInstalled(
        _ handle: WaylandResourceHandle<WlOutputServer>
    ) {
        // A bind can cross global_remove. Its release request remains valid,
        // but the retired output must never send state or enter a surface.
        guard isAdvertised else { return }
        globalState.addResource(handle)
        sendState(to: handle, initial: true, descriptionChanged: true)
    }

    /// Stop advertising this output. Existing wl_output resources remain valid
    /// until their clients release them and keep this value alive through their
    /// binding owner.
    func removeGlobal() {
        globalState.withdraw()
    }

    /// Whether the output's global is still advertised.
    var isAdvertised: Bool { globalState.isAdvertised }

    /// The image description of what the output shows as it is: its ICC
    /// profile when one characterizes it, unless `parametric`, else its
    /// primaries and transfer function. Stable, with its identity, while the
    /// output's color state is.
    func colorDescription(parametric: Bool) -> ImageDescriptionRecord {
        if let cached = colorDescriptions, cached.color == state.color {
            return parametric ? cached.parametric : cached.given
        }
        let given = ImageDescriptionRecord(output: state.color, parametric: false)
        let parametricRecord =
            state.color.iccProfile == nil
            ? given : ImageDescriptionRecord(output: state.color, parametric: true)
        colorDescriptions = (state.color, given, parametricRecord)
        return parametric ? parametricRecord : given
    }

    func registerColorOutput(_ output: WpColorManagementOutput) {
        globalState.registerColorOutput(output)
    }

    /// Apply one complete advertised state and refresh every extant wl_output and
    /// xdg-output binding. XDG v3 synchronizes through the subsequent
    /// wl_output.done emitted by `sendState`.
    func apply(_ newState: OutputState) {
        let descriptionChanged = state.description != newState.description
        let colorChanged = state.color != newState.color
        state = newState
        for xdg in globalState.liveXdgOutputs() {
            xdg.sendDescription(initial: false, descriptionChanged: descriptionChanged)
        }
        // wl_output.done, which `sendState` sends, completes the change.
        if colorChanged {
            for output in globalState.liveColorOutputs() { output.descriptionChanged() }
        }
        let resources = resources
        for resource in resources {
            sendState(to: resource, initial: false, descriptionChanged: descriptionChanged)
        }
    }

    func registerXdgOutput(_ output: XdgOutput) {
        globalState.registerXdgOutput(output)
    }

    /// Names are immutable for the binding lifetime. Descriptions can change.
    private func sendState(
        to resource: WaylandResourceHandle<WlOutputServer>, initial: Bool, descriptionChanged: Bool
    ) {
        let rect = logicalRect(for: resource.clientID)
        resource.sendGeometry(
            x: rect.x, y: rect.y,
            physical_width: state.physicalWidthMM,
            physical_height: state.physicalHeightMM,
            subpixel: .none,
            make: state.make.isEmpty ? "Unknown" : state.make,
            model: state.model.isEmpty ? "Unknown" : state.model,
            transform: .normal)
        resource.sendMode(
            flags: [.current, .preferred],
            width: Int32(bitPattern: state.mode.pixelWidth),
            height: Int32(bitPattern: state.mode.pixelHeight),
            refresh: state.mode.refreshMhz)
        if resource.supportsScale {
            resource.sendScale(factor: Int32(bitPattern: state.scale))
        }
        if initial && resource.supportsName {
            resource.sendName(name: state.name)
        }
        if descriptionChanged && resource.supportsDescription {
            resource.sendDescription(description: state.description)
        }
        if resource.supportsDone {
            resource.sendDone()
        }
    }
}
