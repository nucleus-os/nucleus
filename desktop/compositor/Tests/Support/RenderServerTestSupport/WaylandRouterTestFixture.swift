import Glibc
package import CompositorRenderRuntime
internal import CompositorServer
@testable package import CompositorWaylandRuntime
package import BitmeadowConfig
package import RenderServerRuntime
package import Renderer

/// The compositor's desktop as a session brings it up, over virtual outputs:
/// the same composition, output topology owner, renderer, and presentation
/// reporting the render server runs over DRM connectors. A test declares
/// outputs on the backend and steps presentations, and clients see exactly
/// what a session would send them.
@MainActor
package final class WaylandRouterTestFixture {
    /// The desktop, over the virtual backend.
    package let desktop: Desktop<VirtualOutputBackend>

    /// - Parameters:
    ///   - renderNode: The DRM render node to composite on. Without one the
    ///     server has no renderer and advertises no dma-buf main device, so
    ///     only clients that present without a GPU can attach.
    ///   - outputs: The outputs connected at bring-up.
    ///   - configuredOutputs: The configuration file's output entries.
    ///   - startNs: The backend's time at start; `CLOCK_MONOTONIC` now unless
    ///     a test fixes it.
    package init?(
        renderNode: String? = nil,
        outputs: [VirtualOutputBackend.Output] = [],
        configuredOutputs: [OutputConfig] = [],
        startNs: UInt64? = nil
    ) {
        guard
            let desktop = Desktop(
                defaultScale: 1,
                makeBackend: { server in
                    VirtualOutputBackend(server: server, startNs: startNs)
                })
        else { return nil }
        if let renderNode {
            guard
                desktop.backend.bringUp(renderNode: renderNode, resourceHost: desktop.resourceHost)
            else { return nil }
        }
        for output in outputs { desktop.backend.connect(output) }
        // Input routes without a seat: a test feeds events as devices do.
        guard
            Self.finishing({ await desktop.activate(configuredOutputs: configuredOutputs) }),
            desktop.wayland.configureInput()
        else { return nil }
        self.desktop = desktop
    }

    /// Run a change to the outputs, which ends at once: the virtual backend
    /// answers as it is asked unless a test makes it wait.
    private static func finishing(_ change: @escaping @MainActor () async -> Bool) -> Bool {
        @MainActor final class Reply { var applied: Bool? }
        let reply = Reply()
        Task.immediate { reply.applied = await change() }
        guard let applied = reply.applied else {
            preconditionFailure("the change waits for the backend")
        }
        return applied
    }

    /// `outputID`'s latest composited frame as BGRA pixels; nil without a
    /// render node.
    package func capture(outputID: UInt64) -> RenderCorePixelCapture? {
        desktop.backend.capture(outputID: outputID)
    }

    /// The router graph, which the Wayland runtime owns; the fixture holds no
    /// reference of its own, so the graph never outlives its owner.
    package var runtime: WaylandRouterRuntime { desktop.wayland.routerRuntime }

    /// The virtual output backend.
    package var backend: VirtualOutputBackend { desktop.backend }

    /// Connect `output`, or change the connected output with its id, and
    /// apply it as a hotplug does.
    @discardableResult
    package func connect(_ output: VirtualOutputBackend.Output) -> Bool {
        desktop.backend.connect(output)
        return Self.finishing { [desktop] in await desktop.outputs.reconcile() }
    }

    /// Disconnect the output with `id` and apply it as an unplug does.
    @discardableResult
    package func disconnect(_ id: UInt64) -> Bool {
        desktop.backend.disconnect(id)
        return Self.finishing { [desktop] in await desktop.outputs.reconcile() }
    }

    /// Minimizes or restores the window titled `title` as a taskbar does.
    /// Returns false when no window has that title or it already is.
    @discardableResult
    package func setMinimized(_ minimized: Bool, windowTitled title: String) -> Bool {
        guard let window = desktop.server.windows.windows.first(where: { $0.title == title })
        else { return false }
        let driver = runtime.windowDriver
        return minimized
            ? driver.minimize(windowId: window.id) : driver.unminimize(windowId: window.id)
    }

    /// Make the window titled `title` fill its output, or stop filling it.
    /// Returns false when no window has that title.
    @discardableResult
    package func toggleFullscreen(windowTitled title: String) -> Bool {
        guard let window = desktop.server.windows.windows.first(where: { $0.title == title })
        else { return false }
        runtime.windowDriver.toggleFullscreen(surfaceId: window.surfaceObjectId)
        return true
    }

    /// Run the next frame of each output among `outputIDs` (nil: every
    /// output) with a repaint deadline armed: step the backend's time through
    /// deadlines and flips in order, composing each output once when its
    /// deadline comes, until every frame composed has flipped, so the frames'
    /// sampled surfaces get their frame callbacks and presentation feedback.
    /// Returns whether any output submitted; false, without stepping, when no
    /// deadline is armed.
    @discardableResult
    package func presentFrame(on outputIDs: Set<UInt64>? = nil) -> Bool {
        let all = Set(desktop.server.layout.displays.map(\.id))
        let candidates = outputIDs ?? all
        var composed: Set<UInt64> = []
        var submitted = false
        while true {
            desktop.backend.takeTurn()
            desktop.armFrames()
            let eligible = candidates.subtracting(composed)
            if !composed.isEmpty, desktop.backend.nextFlipNs(outputIDs: composed) == nil {
                return submitted
            }
            let tick = desktop.nextTickNs(outputIDs: eligible)
            let flip = desktop.backend.nextFlipNs(outputIDs: candidates)
            guard let next = [tick, flip].compactMap({ $0 }).min() else { return submitted }
            desktop.backend.advance(toNanoseconds: next)
            guard let tick, tick <= next else { continue }
            let due = eligible.filter { id in
                desktop.server.layout.display(id: id)?.clock.nextTickNs.map { $0 <= next } ?? false
            }
            if renderDueOutputs(due) { submitted = true }
            composed.formUnion(due)
        }
    }

    /// Compose the outputs due among `outputIDs` and return whether one
    /// accepted a frame.
    private func renderDueOutputs(_ outputIDs: Set<UInt64>? = nil) -> Bool {
        let accepted = desktop.backend.submittedFrames
        desktop.renderDueOutputs(outputIDs: outputIDs)
        return desktop.backend.submittedFrames != accepted
    }

    /// Run the session's frame loop until `nanoseconds`: step the backend's
    /// time through every output's deadlines and flips in order, composing
    /// each output whose deadline comes, as the render loop does.
    package func run(untilNanoseconds nanoseconds: UInt64) {
        while true {
            serviceClients(nowNs: desktop.backend.nowNs)
            desktop.armFrames()
            let next = [
                desktop.nextTickNs(), desktop.backend.nextFlipNs(),
                desktop.wayland.nextContentDeadlineNs(),
            ].compactMap { $0 }.min()
            guard let next, next <= nanoseconds else {
                desktop.backend.advance(toNanoseconds: nanoseconds)
                serviceClients(nowNs: nanoseconds)
                return
            }
            desktop.backend.advance(toNanoseconds: next)
            serviceClients(nowNs: next)
            desktop.renderDueOutputs()
        }
    }

    /// Take in what clients sent and hear the renderer's answers, without
    /// composing. A client's first image waits for such an answer, since it
    /// needs memory from the renderer.
    package func dispatchClients() {
        runtime.dispatchClientsNonBlocking()
        desktop.server.settleCursor()
        desktop.backend.takeTurn()
    }

    /// Apply the content updates due at `nanoseconds` and hear the renderer's
    /// answers, as each turn of the session's loop does.
    private func serviceClients(nowNs nanoseconds: UInt64) {
        desktop.wayland.serviceContentUpdates(nowNs: nanoseconds)
        desktop.backend.takeTurn()
    }

    /// Follow real time for one pass: advance the backend's time to
    /// `CLOCK_MONOTONIC` now, flipping what it reaches, and compose every
    /// output whose repaint deadline has come. A test serving a client that
    /// runs in real time calls this each turn of its loop.
    @discardableResult
    package func serveFrames() -> Bool {
        desktop.backend.advanceToMonotonicNow()
        serviceClients(nowNs: desktop.backend.nowNs)
        desktop.armFrames()
        return renderDueOutputs()
    }

    /// The backend's time, on `CLOCK_MONOTONIC`.
    package var nowNs: UInt64 { desktop.backend.nowNs }
}

/// A failed expectation prints what its operands hold. The fixture holds a
/// whole compositor, which takes minutes to print and says nothing.
extension WaylandRouterTestFixture: CustomStringConvertible, CustomReflectable {
    nonisolated package var description: String { "the compositor fixture" }
    nonisolated package var customMirror: Mirror { Mirror(self, children: [:]) }
}
