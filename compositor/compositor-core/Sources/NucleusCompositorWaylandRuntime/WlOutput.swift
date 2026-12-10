// wl_output on the router. Advertises a compositor output through wl_output: on
// bind it sends geometry + mode, then (v2+) scale + done, then (v4+) name +
// description + done. libwayland owns the
// resource/wire mechanics; this owns the advertisement semantics.
//
// The output is the `OutputState` the output topology owner applies; every
// change replaces it whole and re-advertises it to each binding.

import NucleusCompositorServer
import NucleusRenderModel
import WaylandServer
import WaylandServerC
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

    /// The output's logical rect in compositor space, rounded to the wire's
    /// integers. Layer-shell arranges anchored surfaces against it; xdg-output
    /// advertises it.
    var logicalRect: WlRect {
        let rect = state.logicalRect
        return WlRect(
            x: Int32(clamping: Int(rect.x.rounded())),
            y: Int32(clamping: Int(rect.y.rounded())),
            width: Int32(clamping: Int(max(1, rect.width.rounded()))),
            height: Int32(clamping: Int(max(1, rect.height.rounded()))))
    }

    init(state: OutputState) {
        self.state = state
    }

    func installGlobal(_ handle: NucleusWaylandRouter.GlobalHandle?) -> Bool {
        globalState.install(handle)
    }

    func resourceInstalled(
        _ handle: WaylandResourceHandle<WlOutputServer>
    ) {
        globalState.addResource(handle)
        sendState(to: handle)
    }

    /// Stop advertising this output. Existing wl_output resources remain valid
    /// until their clients release them and keep this value alive through their
    /// binding owner.
    func removeGlobal() {
        globalState.withdraw()
    }

    /// Apply one complete advertised state and refresh every extant wl_output and
    /// xdg-output binding. XDG v3 synchronizes through the subsequent
    /// wl_output.done emitted by `sendState`.
    func apply(_ newState: OutputState) {
        state = newState
        for xdg in globalState.liveXdgOutputs() {
            xdg.sendDescription()
        }
        let resources = resources
        for resource in resources {
            sendState(to: resource)
        }
    }

    func registerXdgOutput(_ output: XdgOutput) {
        globalState.registerXdgOutput(output)
    }

    /// Emit the full advertisement to one freshly bound resource. Event set is
    /// version-gated exactly as wl_output specifies.
    private func sendState(
        to resource: WaylandResourceHandle<WlOutputServer>
    ) {
        let rect = logicalRect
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
        if resource.supportsName {
            resource.sendName(name: state.name)
            resource.sendDescription(description: state.description)
        }
        if resource.supportsDone {
            resource.sendDone()
        }
    }
}
