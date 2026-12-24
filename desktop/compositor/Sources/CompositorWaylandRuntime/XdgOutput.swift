// xdg-output-unstable-v1 on the router — advertises each output's compositor-space
// logical geometry (position, size) and user-facing name/description. The manager
// mints a per-(client, wl_output) zxdg_output_v1 that sources its description from
// the WlOutput model (resolved straight from the wl_output resource — no sink seam)
// and emits it on creation and every topology update. Read-only from the client;
// the compositor owns all output geometry.

import RenderModel
import WaylandServer
import WaylandServerDispatch

@MainActor
@safe final class XdgOutputManager {
}

extension XdgOutputManager: ZxdgOutputManagerV1Requests {
    func getXdgOutput(
        _ request: WaylandRequest<ZxdgOutputManagerV1Server>,
        id: WlNewId<ZxdgOutputV1Server>,
        output outputRes: WaylandBorrowedObject<WlOutputServer>
    ) {
        guard let binding = outputRes.owner(as: WlOutputBinding.self) else { return }
        let output = binding.output
        _ = id.create(
            owner: { handle in
                XdgOutput(resource: handle, output: output)
            },
            installed: { xdgOutput in
                guard output.isAdvertised else { return }
                output.registerXdgOutput(xdgOutput)
                xdgOutput.sendDescription(initial: true, descriptionChanged: true)
                if xdgOutput.usesOutputDone && binding.resource.supportsDone {
                    binding.resource.sendDone()
                }
            })
    }
}

/// One client's view of one output's logical geometry. Sources from the WlOutput.
@MainActor
@safe final class XdgOutput {
    private weak var output: WlOutput?
    private let resource: WaylandResourceHandle<ZxdgOutputV1Server>

    init(resource: WaylandResourceHandle<ZxdgOutputV1Server>, output: WlOutput) {
        self.resource = resource
        self.output = output
    }

    var clientID: WaylandClientID? { resource.clientID }
    var usesOutputDone: Bool { (resource.version ?? 0) >= 3 }

    func sendDescription(initial: Bool, descriptionChanged: Bool) {
        guard let output else { return }
        let r = output.logicalRect(for: clientID)
        resource.sendLogicalPosition(x: r.x, y: r.y)
        resource.sendLogicalSize(width: r.width, height: r.height)
        if initial && resource.supportsName {
            resource.sendName(name: output.state.name)
        }
        if descriptionChanged && (initial || usesOutputDone) && resource.supportsDescription {
            resource.sendDescription(description: output.state.description)
        }
        // Version 3 uses wl_output.done as the synchronization point and retires
        // zxdg_output_v1.done.
        if !usesOutputDone {
            resource.sendDone()
        }
    }
}
