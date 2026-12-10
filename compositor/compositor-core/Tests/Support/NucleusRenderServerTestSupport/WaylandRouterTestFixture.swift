package import NucleusCompositorServer
import NucleusCompositorServerTypes
package import NucleusCompositorWaylandRuntime
import NucleusCompositorWindowManager
import NucleusCompositorWindowScene
import NucleusLayers

/// Owns the complete server-side graph used by cross-package Wayland wire
/// tests, as production does: the Wayland runtime owns the router graph, and
/// the exposed runtime is the graph production activation constructs.
@MainActor
package final class WaylandRouterTestFixture {
    private let server: NucleusCompositorServer
    private let windowManager: WindowManager
    /// The runtime as the render server drives it, outputs included.
    package let wayland: WaylandRuntime
    /// The router graph, which the Wayland runtime owns; the fixture holds no
    /// reference of its own, so the graph never outlives its owner.
    package var runtime: WaylandRouterRuntime {
        guard let runtime = wayland.routerRuntime else {
            preconditionFailure("the fixture activated the router")
        }
        return runtime
    }
    /// The server holds its render service weakly; the fixture keeps it alive.
    private let renderService: (any CompositorRenderService)?
    private var nextSubmissionID: UInt64 = 1

    /// - Parameter renderService: What the server renders through. Without
    ///   one it advertises no dma-buf main device, so only clients that
    ///   present without a GPU can attach.
    package init?(renderService: (any CompositorRenderService)? = nil) {
        let server = NucleusCompositorServer()
        server.renderService = renderService
        let windowManager = WindowManager(server: server)
        let wayland = WaylandRuntime(server: server, windowManager: windowManager)
        let sink = InMemoryCommitSink()
        wayland.activateRouter(author: WindowSceneAuthor(commitSinkFactory: { sink }))
        guard wayland.routerRuntime != nil else { return nil }

        self.server = server
        self.windowManager = windowManager
        self.wayland = wayland
        self.renderService = renderService
    }

    /// Adds an output at the layout's origin as the render server's topology
    /// does: a display in the server's layout, which places windows and
    /// decides the outputs each presented window enters, and the `wl_output`
    /// global clients bind.
    package func addOutput(
        id: UInt64, pixelWidth: Int32, pixelHeight: Int32, refreshMhz: Int32,
        fractionalScale: Double, physicalWidthMM: Int32, physicalHeightMM: Int32
    ) throws {
        let integerScale = Int32(fractionalScale.rounded(.up))
        let logicalWidth = Int32((Double(pixelWidth) / fractionalScale).rounded())
        let logicalHeight = Int32((Double(pixelHeight) / fractionalScale).rounded())
        var mode = WireDisplayMode()
        mode.pixelWidth = UInt32(pixelWidth)
        mode.pixelHeight = UInt32(pixelHeight)
        mode.refreshMhz = refreshMhz
        try server.displayAdd(
            id: id,
            configuration: WireDisplayConfiguration(
                enabled: true, primary: true, scale: UInt32(integerScale),
                logicalWidth: Double(logicalWidth), logicalHeight: Double(logicalHeight),
                fractionalScale: fractionalScale, mode: mode))
        unsafe wayland.addOutput(
            id, 0, 0, physicalWidthMM, physicalHeightMM, pixelWidth, pixelHeight, refreshMhz,
            integerScale, logicalWidth, logicalHeight, fractionalScale, nil, nil)
    }

    /// Minimizes or restores the window titled `title`, as the window
    /// manager does. Returns false when no window has that title.
    @discardableResult
    package func setMinimized(_ minimized: Bool, windowTitled title: String) -> Bool {
        guard let window = server.windows.windows.first(where: { $0.title == title })
        else { return false }
        window.minimized = minimized
        return true
    }

    /// Presents one frame on output `outputID` as the output's frame clock and
    /// a vblank do: composes its scene, which enters each presented window on
    /// the output, then submits and presents the frame sampling
    /// `iosurfaceIDs`, which completes those commits' frame callbacks and
    /// presentation feedback.
    package func presentFrame(
        outputID: UInt64, sampling iosurfaceIDs: [UInt64], atNanoseconds time: UInt64
    ) {
        _ = wayland.authorSceneFrame(outputId: outputID, predictedPresentNs: time)
        let submissionID = nextSubmissionID
        nextSubmissionID += 1
        wayland.noteSubmitted(
            outputID: outputID, outputGeneration: 0, submissionID: submissionID,
            targetPresentationNs: time, sampledIOSurfaceIDs: iosurfaceIDs, directScanout: false)
        wayland.notePresented(
            outputID, 0, submissionID, time, 16_666_666, submissionID, variableRefresh: false)
    }
}
