import Glibc
package import NucleusCompositorRenderRuntime
internal import NucleusCompositorServer
package import NucleusCompositorWaylandRuntime
package import NucleusConfig
package import NucleusRenderServerRuntime
package import NucleusRenderer

/// The compositor's desktop as a session brings it up, over virtual outputs:
/// the same composition, output topology owner, renderer, and presentation
/// reporting the render server runs over DRM connectors. A test declares
/// outputs on the backend and steps presentations, and clients see exactly
/// what a session would send them.
@MainActor
package final class WaylandRouterTestFixture {
    /// The desktop, over the virtual backend.
    package let desktop: Desktop<VirtualOutputBackend>
    private var frameBuildID: UInt64 = 0

    /// - Parameters:
    ///   - renderNode: The DRM render node to composite on. Without one the
    ///     server has no renderer and advertises no dma-buf main device, so
    ///     only clients that present without a GPU can attach.
    ///   - outputs: The outputs connected at bring-up.
    ///   - configuredOutputs: The configuration file's output entries.
    package init?(
        renderNode: String? = nil,
        outputs: [VirtualOutputBackend.Output] = [],
        configuredOutputs: [OutputConfig] = []
    ) {
        let desktop = Desktop(defaultScale: 1) { server, store in
            VirtualOutputBackend(server: server, store: store)
        }
        if let renderNode {
            guard
                desktop.backend.bringUp(renderNode: renderNode, resourceHost: desktop.resourceHost)
            else { return nil }
            let wayland = desktop.wayland
            desktop.backend.installSurfaceRetirement { [weak wayland] in
                wayland?.noteSurfaceBufferRetired($0)
            }
        }
        for output in outputs { desktop.backend.connect(output) }
        guard desktop.activate(configuredOutputs: configuredOutputs),
            desktop.wayland.routerRuntime != nil
        else {
            desktop.backend.shutdown()
            return nil
        }
        self.desktop = desktop
    }

    /// Clients go before the renderer they hand buffers to, as at session
    /// end.
    isolated deinit {
        desktop.wayland.disconnectClients()
        desktop.backend.shutdown()
    }

    /// `outputID`'s latest composited frame as BGRA pixels; nil without a
    /// render node.
    package func capture(outputID: UInt64) -> RenderCorePixelCapture? {
        desktop.backend.capture(outputID: outputID)
    }

    /// The router graph, which the Wayland runtime owns; the fixture holds no
    /// reference of its own, so the graph never outlives its owner.
    package var runtime: WaylandRouterRuntime {
        guard let runtime = desktop.wayland.routerRuntime else {
            preconditionFailure("the fixture activated the router")
        }
        return runtime
    }

    /// The virtual output backend.
    package var backend: VirtualOutputBackend { desktop.backend }

    /// Connect `output`, or change the connected output with its id, and
    /// apply it as a hotplug does.
    @discardableResult
    package func connect(_ output: VirtualOutputBackend.Output) -> Bool {
        desktop.backend.connect(output)
        return desktop.outputs.reconcile()
    }

    /// Disconnect the output with `id` and apply it as an unplug does.
    @discardableResult
    package func disconnect(_ id: UInt64) -> Bool {
        desktop.backend.disconnect(id)
        return desktop.outputs.reconcile()
    }

    /// Minimizes or restores the window titled `title`, as the window
    /// manager does. Returns false when no window has that title.
    @discardableResult
    package func setMinimized(_ minimized: Bool, windowTitled title: String) -> Bool {
        guard let window = desktop.server.windows.windows.first(where: { $0.title == title })
        else { return false }
        window.minimized = minimized
        return true
    }

    /// Render every output in `outputIDs` (nil: every output) with a redraw
    /// queued, as the render loop does, aiming each frame at
    /// `presentationNs`, then present them there: the frames' sampled
    /// surfaces get their frame callbacks and presentation feedback. Returns
    /// whether any output submitted.
    @discardableResult
    package func presentFrame(
        at presentationNs: UInt64? = nil, on outputIDs: Set<UInt64>? = nil
    ) -> Bool {
        let target = presentationNs ?? Self.monotonicNowNs()
        frameBuildID &+= 1
        let submitted = desktop.renderDueOutputs(
            nowNs: .max, frameBuildID: frameBuildID, presentationNs: target,
            outputIDs: outputIDs)
        desktop.backend.advance(toNanoseconds: target)
        return submitted
    }

    private static func monotonicNowNs() -> UInt64 {
        var now = timespec()
        unsafe clock_gettime(CLOCK_MONOTONIC, &now)
        return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
    }
}
