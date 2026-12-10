import Glibc
package import NucleusCompositorRenderRuntime
package import NucleusCompositorServer
package import NucleusCompositorWaylandRuntime
package import NucleusConfig
package import NucleusRenderServerRuntime

/// The compositor's desktop as a session brings it up, over virtual outputs:
/// the same composition, output topology owner, and presentation reporting
/// the render server runs over DRM connectors. A test declares outputs on
/// the backend and steps presentations, and clients see exactly what a
/// session would send them.
@MainActor
package final class WaylandRouterTestFixture {
    /// The desktop, over the virtual backend.
    package let desktop: Desktop<VirtualOutputBackend>
    /// The server holds its render service weakly; the fixture keeps it alive.
    private let renderService: (any CompositorRenderService)?
    private var frameBuildID: UInt64 = 0

    /// - Parameters:
    ///   - renderService: What the server renders through. Without one it
    ///     advertises no dma-buf main device, so only clients that present
    ///     without a GPU can attach.
    ///   - outputs: The outputs connected at bring-up.
    ///   - configuredOutputs: The configuration file's output entries.
    package init?(
        renderService: (any CompositorRenderService)? = nil,
        outputs: [VirtualOutputBackend.Output] = [],
        configuredOutputs: [OutputConfig] = []
    ) {
        let desktop = Desktop(defaultScale: 1) { _, store in VirtualOutputBackend(store: store) }
        desktop.server.renderService = renderService
        for output in outputs { desktop.backend.connect(output) }
        guard desktop.activate(configuredOutputs: configuredOutputs),
            desktop.wayland.routerRuntime != nil
        else { return nil }
        self.desktop = desktop
        self.renderService = renderService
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
