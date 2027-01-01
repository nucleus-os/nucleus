// The production owner of the live Wayland router: constructs every protocol impl,
// wires each one's delegate to the matching driver, registers all globals, and
// holds the whole graph alive for the compositor's lifetime. It is one object the
// compositor runtime owns, built once.
//
// Lifetime: the router retains each protocol impl (its `impls` array is the bind
// data owner). The protocol impls hold their delegates WEAKLY, so this type
// strong-holds the drivers + the scene feeder; each driver retains the model and
// the siblings it was built from. Input dispatch and Xwayland are built on this
// graph later; `attach` hands the graph weak references to them.
//
// Construction assembles the protocol graph; compositor bring-up then publishes
// the socket, seeds outputs and seat state, and registers the display event-loop
// fd with the reactor.
//
// WaylandDisplay publishes wl_shm. Surface commits retain immutable snapshots.

internal import CompositorServer
internal import CompositorWindowScene
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@MainActor
package final class WaylandRouterRuntime {
    let model: RouterModel
    let router: BitmeadowWaylandRouter
    let feeder: SceneFeeder
    /// Resolves the surface under a point against the window model.
    let hitTester: RouterHitTester
    /// The running Xwayland integration, attached once it is brought up.
    private weak var xwaylandHost: XwaylandHost?

    // Drivers — strong-held (the protocol impls reference them weakly). The window
    // driver is reachable so the input-bridge crossings can drive imperative window
    // commands (focus/maximize/fullscreen/close) by surface id.
    /// The one owner of keyboard focus.
    let seatDriver: RouterSeatDriver
    let windowDriver: RouterWindowDriver
    /// Drives the Swift window model for router-attached Xwayland windows. Reachable
    /// so the XWm-sink crossings (RouterXwaylandBridge) can drive it by window id.
    let xwaylandDriver: RouterXwaylandDriver
    private let renderDriver: RouterRenderDriver
    private let dataDeviceDriver: RouterDataDeviceDriver
    let sessionLockDriver: RouterSessionLockDriver

    // Impls needing post-construction access (live outputs refresh on `seat`/outputs;
    // the lock manager emits `locked` from the present path; the rest are retained by
    // the router's `impls` array via register).
    let compositor: WlCompositor
    let xdgShell: XdgShell
    let seat: WlSeat
    let sessionLock: SessionLockManager
    let idle: IdleManager
    let dataDevice: WlDataDeviceManager
    let textInputSeat: TextInputSeat
    let tablet: TabletManager
    let screencopy: ScreencopyManager
    /// Copies of outputs' frames, delivered with their presentations.
    let frameCopies: FrameCopyScheduler
    /// The read-only window list, whose handles name toplevels to other
    /// protocols.
    let toplevelList: ExtForeignToplevelList
    /// Copy-capture sessions on outputs and toplevels.
    let imageCopyCapture: ExtImageCopyCaptureManager
    /// Offers direct-scanout candidates their output's scanout tranche.
    let dmabuf: ZwpLinuxDmabuf
    private let gamma: ZwlrGammaControlManager
    /// The input feed queries this by surface id to clamp/freeze the cursor under an
    /// active pointer constraint (the seat owns the relative/locked motion delivery).
    let pointerConstraints: PointerConstraintsManager
    /// Display configuration for wlr-randr, kanshi, and settings panels.
    let outputManagement: OutputManagement
    /// Sandbox identities. Consulted by the host's single display filter.
    let securityContext: SecurityContextManager
    private let virtualKeyboard: VirtualKeyboardManager
    private let virtualPointer: VirtualPointerManager
    private let xwaylandShell: XwaylandShellManager

    /// - Parameter allowsGlobal: Whether a client may see a global, by
    ///   interface name; the display consults it for every client.
    /// - Parameter actsAsUser: Whether a client's virtual devices are the
    ///   seat's own, with the desktop's shortcuts and focus.
    init?(
        author: WindowSceneAuthor,
        model: RouterModel,
        allowsGlobal: @escaping @MainActor (WaylandClientID, String) -> Bool,
        actsAsUser: @escaping @MainActor (WaylandClientID) -> Bool
    ) {
        guard let router = BitmeadowWaylandRouter() else { return nil }
        router.display.setGlobalFilter(allowsGlobal)
        let server = model.server
        // Client images are copied into the renderer's staging, which it
        // transfers from and frees. Without a renderer they stay in the
        // display, and what an ended one left is freed here: no other work on
        // its device is left to hold up.
        router.display.shmStorage = WaylandShmStorageSupplier(
            request: { [weak server] byteCount, answer in
                guard let renderService = server?.renderService else { return answer(nil) }
                renderService.requestClientStaging(byteCount: byteCount) {
                    answer($0.map(RendererShmStorage.init))
                }
            },
            release: { [weak server] free, freed in
                guard let renderService = server?.renderService else {
                    free()
                    Task { freed() }
                    return
                }
                renderService.releaseClientStaging(free, freed: freed)
            })
        let feeder = SceneFeeder(author: author, model: model)

        // Protocol impls.
        let compositor = WlCompositor(scheduling: SurfaceScheduling(model), feeder: feeder)
        let hitTester = RouterHitTester(
            server: server, compositor: compositor, gate: model.sessionLockGate)
        let subcompositor = WlSubcompositor()
        let seat = WlSeat(inputState: model, display: router.display)
        let xdgShell = XdgShell(display: router.display)
        let layerShell = ZwlrLayerShell(display: router.display)
        let xdgOutput = XdgOutputManager()
        let cursorShape = CursorShapeManager()
        let decoration = XdgDecorationManager()
        let xdgActivation = XdgActivationManager()
        let xdgForeign = XdgForeign()
        let viewporter = WpViewporter()
        let fractionalScale = WpFractionalScaleManager()
        let alphaModifier = WpAlphaModifierManager()
        // Every GPU's renderer converts a client's color space alike.
        let colorManager = WpColorManager { [weak server] in
            server?.primaryRenderDevice?.prepareColorSpace ?? { _ in nil }
        }
        let colorRepresentation = WpColorRepresentationManager()
        let idle = IdleManager()
        let blur = OrgKdeKwinBlurManager()
        let backgroundEffect = ExtBackgroundEffectManager()
        let presentation = WpPresentation()
        let dmabuf = ZwpLinuxDmabuf()
        let syncobj = WpLinuxDrmSyncobjManager { [weak server] in server?.clientSynchronization }
        let fifo = WpFifoManager()
        let commitTiming = WpCommitTimingManager()
        let screencopy = ScreencopyManager()
        let gamma = ZwlrGammaControlManager()
        let dataDevice = WlDataDeviceManager(
            compositor: compositor,
            hitTester: hitTester,
            dataExchange: server.dataExchange,
            display: router.display)
        seat.dataDeviceManager = dataDevice
        let textInputSeat = TextInputSeat(seat: seat)
        seat.textInputSeat = textInputSeat
        let sessionLock = SessionLockManager(
            display: router.display)
        let relativePointer = RelativePointerManager()
        let pointerGestures = PointerGestureManager(seat: seat)
        let tablet = TabletManager(hitTester: hitTester, seat: seat)
        let virtualKeyboard = VirtualKeyboardManager(
            seat: seat, textInput: textInputSeat, actsAsUser: actsAsUser)
        let virtualPointer = VirtualPointerManager(seat: seat)
        let pointerConstraints = PointerConstraintsManager()
        // Xwayland surface association. Dormant until Xwayland attaches to the
        // router at the socket handover; reports pairings to the Swift XWM directly.
        let xwaylandShell = XwaylandShellManager()
        // Taskbar / window-list projection of the Swift window model.
        let foreignToplevel = ZwlrForeignToplevelManager(
            compositor: compositor, server: server)
        let toplevelList = ExtForeignToplevelList(server: server)
        let imageCopyCapture = ExtImageCopyCaptureManager(server: server)
        // Workspace / virtual-desktop pager projection of the Spaces model.
        let extWorkspace = ExtWorkspaceManager(
            compositor: compositor, projection: WorkspaceProjection(model))
        // Privileged clipboard manager — shares the wl_data_device selection.
        let extDataControl = ExtDataControlManager(dataDevice: dataDevice)

        // Drivers.
        let seatDriver = RouterSeatDriver(
            seat: seat, compositor: compositor, model: model)
        let windowDriver = RouterWindowDriver(
            seatDriver: seatDriver, compositor: compositor, feeder: feeder,
            model: model)
        seatDriver.windowDriver = windowDriver
        server.onShownWorkspaceChange = { [weak windowDriver] in
            windowDriver?.shownWorkspaceChanged(on: $0)
        }
        let xwaylandDriver = RouterXwaylandDriver(
            seatDriver: seatDriver, compositor: compositor, feeder: feeder,
            sceneDriver: windowDriver.sceneDriver, windowDriver: windowDriver,
            model: model)
        windowDriver.xwaylandDriver = xwaylandDriver
        server.windows.onReorder = { [weak xwaylandDriver] in
            xwaylandDriver?.xwaylandHost?.xwm?.refreshClientLists()
        }
        let frameCopies = FrameCopyScheduler(server: server)
        let renderDriver = RouterRenderDriver(server: server, frameCopies: frameCopies)
        renderDriver.compositor = compositor
        renderDriver.feeder = feeder
        let dataDeviceDriver = RouterDataDeviceDriver(compositor: compositor) { [weak server] in
            server?.seatFocus.keyboardSurfaceID ?? 0
        }
        let sessionLockDriver = RouterSessionLockDriver(
            gate: model.sessionLockGate, feeder: feeder, seatDriver: seatDriver,
            sceneDriver: windowDriver.sceneDriver, sessionLock: sessionLock)

        // Wire delegates. The window driver answers every shell/scene/decoration/
        // activation/foreign/cursor seam; the render driver every render/DRM seam.
        compositor.sceneDelegate = windowDriver
        textInputSeat.popupDelegate = windowDriver
        // The taskbar funnels its control verbs through the window driver.
        foreignToplevel.actions = windowDriver
        xdgShell.delegate = windowDriver
        layerShell.delegate = windowDriver
        cursorShape.delegate = windowDriver
        decoration.delegate = windowDriver
        xdgActivation.delegate = windowDriver
        xdgActivation.seat = seat
        xdgForeign.delegate = windowDriver
        dmabuf.delegate = renderDriver
        screencopy.delegate = renderDriver
        imageCopyCapture.capture = renderDriver
        imageCopyCapture.windowLayers = { [weak feeder] in feeder?.captureLayers(ofWindow: $0) }
        feeder.onWindowContentChanged = { [weak imageCopyCapture] in
            imageCopyCapture?.windowContentChanged(contextID: $0)
        }
        imageCopyCapture.start()
        gamma.delegate = renderDriver
        dataDevice.delegate = dataDeviceDriver
        sessionLock.delegate = sessionLockDriver
        backgroundEffect.delegate = feeder
        blur.delegate = feeder
        // The seat owns relative-pointer emission + pointer-constraint application on
        // the motion path; hand it the two managers (retained by the router globals).
        seat.relativePointer = relativePointer
        seat.pointerGestures = pointerGestures
        seat.pointerConstraints = pointerConstraints
        // The feeder resolves router surfaces to push per-frame output membership.
        feeder.compositor = compositor
        // The production global catalog. Versions and bind-time behavior live
        // here so the advertised protocol contract is one composition decision.
        compositor.register(in: router)
        router.addGlobal(
            WlSubcompositorServer.global(
                implementation: subcompositor))
        seat.register(in: router)
        router.addGlobal(
            XdgWmBaseServer.global(
                implementation: xdgShell,
                advertisedVersion: 4,
                owner: { shell, resource in
                    XdgWmBaseBinding(shell, resource: resource)
                }))
        router.addGlobal(
            ZwlrLayerShellV1Server.global(
                implementation: layerShell, advertisedVersion: 4))
        router.addGlobal(
            ZxdgOutputManagerV1Server.global(
                implementation: xdgOutput, advertisedVersion: 3))
        router.addGlobal(
            WpCursorShapeManagerV1Server.global(
                implementation: cursorShape, advertisedVersion: 1))
        router.addGlobal(
            ZxdgDecorationManagerV1Server.global(
                implementation: decoration, advertisedVersion: 2))
        router.addGlobal(
            XdgActivationV1Server.global(
                implementation: xdgActivation))
        router.addGlobal(
            ZxdgExporterV2Server.global(
                implementation: xdgForeign,
                owner: { foreign, _ in XdgForeignBinding(foreign) }))
        router.addGlobal(
            ZxdgImporterV2Server.global(
                implementation: xdgForeign,
                owner: { foreign, _ in XdgForeignBinding(foreign) }))
        router.addGlobal(
            WpViewporterServer.global(
                implementation: viewporter))
        router.addGlobal(
            WpFifoManagerV1Server.global(
                implementation: fifo))
        router.addGlobal(
            WpCommitTimingManagerV1Server.global(
                implementation: commitTiming))
        router.addGlobal(
            WpFractionalScaleManagerV1Server.global(
                implementation: fractionalScale))
        router.addGlobal(
            WpAlphaModifierV1Server.global(
                implementation: alphaModifier))
        router.addGlobal(
            WpColorManagerV1Server.global(
                implementation: colorManager,
                installed: { manager, handle in manager.advertise(to: handle) }))
        router.addGlobal(
            WpColorRepresentationManagerV1Server.global(
                implementation: colorRepresentation,
                installed: { manager, handle in manager.advertise(to: handle) }))
        router.addGlobal(
            ZwpIdleInhibitManagerV1Server.global(
                implementation: idle))
        router.addGlobal(
            ExtIdleNotifierV1Server.global(
                implementation: idle, advertisedVersion: 2))
        router.addGlobal(
            OrgKdeKwinBlurManagerServer.global(
                implementation: blur))
        router.addGlobal(
            ExtBackgroundEffectManagerV1Server.global(
                implementation: backgroundEffect,
                installed: { manager, handle in
                    handle.sendCapabilities(
                        flags: ExtBackgroundEffectManagerV1Capability(
                            rawValue: manager.capabilities))
                }))
        router.addGlobal(
            WpPresentationServer.global(
                implementation: presentation,
                advertisedVersion: 3,
                installed: { _, handle in
                    handle.sendClockId(clk_id: WpPresentation.clockID)
                }))
        dmabuf.register(in: router)
        router.addGlobal(
            WpLinuxDrmSyncobjManagerV1Server.global(
                implementation: syncobj))
        screencopy.register(in: router)
        router.addGlobal(
            ExtOutputImageCaptureSourceManagerV1Server.global(
                implementation: ExtOutputImageCaptureSourceManager()))
        router.addGlobal(
            ExtForeignToplevelImageCaptureSourceManagerV1Server.global(
                implementation: ExtForeignToplevelImageCaptureSourceManager(list: toplevelList)))
        router.addGlobal(
            ExtImageCopyCaptureManagerV1Server.global(implementation: imageCopyCapture))
        router.addGlobal(
            ZwlrGammaControlManagerV1Server.global(
                implementation: gamma))
        router.addGlobal(
            WlDataDeviceManagerServer.global(
                implementation: dataDevice, advertisedVersion: 3))
        router.addGlobal(
            ExtSessionLockManagerV1Server.global(
                implementation: sessionLock))
        router.addGlobal(
            ZwpRelativePointerManagerV1Server.global(
                implementation: relativePointer))
        router.addGlobal(
            ZwpPointerGesturesV1Server.global(
                implementation: pointerGestures))
        router.addGlobal(
            ZwpTabletManagerV2Server.global(
                implementation: tablet))
        router.addGlobal(
            ZwpVirtualKeyboardManagerV1Server.global(
                implementation: virtualKeyboard))
        router.addGlobal(
            ZwlrVirtualPointerManagerV1Server.global(
                implementation: virtualPointer))
        router.addGlobal(
            ZwpPointerConstraintsV1Server.global(
                implementation: pointerConstraints))
        router.addGlobal(
            XwaylandShellV1Server.global(
                implementation: xwaylandShell))
        router.addGlobal(
            ZwlrForeignToplevelManagerV1Server.global(
                implementation: foreignToplevel,
                advertisedVersion: 3,
                owner: { manager, handle in
                    ForeignToplevelClient(resource: handle, manager: manager)
                },
                installed: { _, projection, _ in projection.start() }))
        router.addGlobal(
            ExtForeignToplevelListV1Server.global(
                implementation: toplevelList,
                owner: { list, handle in
                    ExtForeignToplevelListClient(resource: handle, list: list)
                },
                installed: { _, projection, _ in projection.start() }))
        router.addGlobal(
            ExtWorkspaceManagerV1Server.global(
                implementation: extWorkspace,
                owner: { manager, handle in
                    ExtWorkspaceClient(resource: handle, manager: manager)
                },
                installed: { _, projection, _ in projection.start() }))
        router.addGlobal(
            ExtDataControlManagerV1Server.global(
                implementation: extDataControl))
        dataDevice.addSelectionObserver(extDataControl)
        router.addGlobal(
            ZwpTextInputManagerV3Server.global(
                implementation: textInputSeat, advertisedVersion: 2))
        router.addGlobal(
            ZwpInputMethodManagerV2Server.global(
                implementation: textInputSeat))
        let outputManagement = OutputManagement(compositor: compositor)
        router.addGlobal(
            ZwlrOutputManagerV1Server.global(
                implementation: outputManagement,
                advertisedVersion: 4,
                owner: { manager, handle in
                    OutputManagementClient(resource: handle, manager: manager)
                },
                installed: { manager, client, _ in manager.register(client) }))
        // Sandbox identity. The display filter itself is installed once by
        // RouterHost, which consults this manager — a second installation here
        // would silently replace the Xwayland rule rather than compose with it.
        let securityContext = SecurityContextManager(display: router.display)
        router.addGlobal(
            WpSecurityContextManagerV1Server.global(
                implementation: securityContext))

        // The compositor impl owns the live-surface registry the frame/presentation
        // completion crossings iterate.
        router.compositor = compositor

        self.model = model
        self.router = router
        self.feeder = feeder
        self.hitTester = hitTester
        self.virtualKeyboard = virtualKeyboard
        self.virtualPointer = virtualPointer
        self.xwaylandShell = xwaylandShell
        self.seatDriver = seatDriver
        self.windowDriver = windowDriver
        self.xwaylandDriver = xwaylandDriver
        self.renderDriver = renderDriver
        self.dataDeviceDriver = dataDeviceDriver
        self.sessionLockDriver = sessionLockDriver
        self.compositor = compositor
        self.xdgShell = xdgShell
        self.seat = seat
        self.sessionLock = sessionLock
        self.idle = idle
        self.dataDevice = dataDevice
        self.textInputSeat = textInputSeat
        self.tablet = tablet
        self.screencopy = screencopy
        self.frameCopies = frameCopies
        self.toplevelList = toplevelList
        self.imageCopyCapture = imageCopyCapture
        self.dmabuf = dmabuf
        self.gamma = gamma
        self.pointerConstraints = pointerConstraints
        self.securityContext = securityContext
        self.outputManagement = outputManagement
    }

    /// Adopt one already-connected Wayland client endpoint.
    ///
    /// This consumes the descriptor on every outcome. This is also the
    /// deterministic connection seam used by in-process protocol fixtures.
    package func attachClient(fileDescriptor: Int32) -> Bool {
        router.display.adoptClient(fd: WaylandOwnedFileDescriptor(fileDescriptor)) != nil
    }

    package var hasPendingStorage: Bool { router.display.hasPendingStorage }

    /// Process all currently-ready client requests and flush queued events
    /// without waiting for new work.
    package func dispatchClientsNonBlocking() {
        router.display.dispatch()
        router.display.flushClients()
    }

    func setFixtureKeyboardFocus(surfaceID: UInt32) {
        seatDriver.setKeyboardFocus(toSurfaceId: surfaceID)
    }

    /// Add or update one stable connector identity.
    func applyOutput(_ state: OutputState) {
        followLargestScale(adopting: state)
        if let output = compositor.output(id: state.id) {
            output.apply(state)
            compositor.outputStateChanged(id: state.id)
            imageCopyCapture.outputChanged(state.id)
            xdgShell.outputTopologyChanged()
            outputTopologyChangedForXwayland()
            return
        }
        let output = WlOutput(state: state, xwayland: compositor.xwayland)
        guard output.register(in: router) else { return }
        // The compositor also retains the output so surfaces can resolve their
        // overlapping DisplayIDs to bound wl_output resources for enter/leave.
        compositor.addOutput(output)
        xdgShell.outputTopologyChanged()
        outputTopologyChangedForXwayland()
    }

    @discardableResult
    func prepareOutputRemoval(_ outputID: UInt64) -> Bool {
        guard let output = compositor.output(id: outputID)
        else { return false }
        feeder.outputRemoved(outputID)
        frameCopies.outputRemoved(outputID)
        imageCopyCapture.outputRemoved(outputID)
        gamma.outputRemoved(output)
        return compositor.prepareOutputRemoval(id: outputID)
    }

    func finishOutputRemoval(_ outputID: UInt64) {
        guard compositor.finishOutputRemoval(id: outputID) != nil
        else { return }
        followLargestScale()
        xdgShell.outputTopologyChanged()
        outputTopologyChangedForXwayland()
    }

    /// X clients draw at the largest scale of the outputs, `state`'s among
    /// them. When that changes, the X server hears where the others are again,
    /// before it hears of `state`.
    private func followLargestScale(adopting state: OutputState? = nil) {
        let others = compositor.outputs.filter { $0.outputId != state?.id }
        let scales =
            others.map(\.state.fractionalScale) + [state?.fractionalScale].compactMap(\.self)
        guard compositor.xwayland.follow(scales) else { return }
        for output in others { output.xwaylandScaleChanged() }
    }

    func removeOutput(_ outputID: UInt64) {
        guard prepareOutputRemoval(outputID) else { return }
        finishOutputRemoval(outputID)
    }

    private func outputTopologyChangedForXwayland() {
        xwaylandDriver.outputTopologyChanged()
        xwaylandHost?.updateScale()
    }

    /// Route the graph's input-side requests (interactive grabs, virtual
    /// devices, drag targets) to `input`, or drop them with nil.
    func attach(input: InputDispatch?) {
        windowDriver.input = input
        dataDevice.input = input
        sessionLockDriver.input = input
        virtualKeyboard.input = input
        virtualPointer.input = input
    }

    /// Route window configuration and surface association to the running
    /// Xwayland integration, or drop them with nil.
    func attach(xwayland: XwaylandHost?) {
        xwaylandHost = xwayland
        windowDriver.attach(xwayland: xwayland)
        xwaylandDriver.xwaylandHost = xwayland
        xwaylandShell.xwaylandHost = xwayland
    }

    /// Apply the content updates and layout transactions ready at `nowNs`,
    /// then publish the scene. `targets` holds the presentation each output
    /// composing now aims at. A transaction still waiting keeps a wake armed
    /// for its timeout on every output, so the latch comes even when nothing
    /// else redraws. Once the outputs have sampled the frame,
    /// `finishContentLatch` releases what the latch held.
    func latchScene(nowNs: UInt64, targets: [UInt64: UInt64]) {
        let server = model.server
        let transactions = model.transactions
        compositor.latchContentUpdates(ContentLatch(nowNs: nowNs, targets: targets))
        for applied in transactions.latch(nowNs: nowNs) {
            guard let window = server.window(id: applied.windowID) else { continue }
            window.setFrame(applied.frame, motion: applied.animated ? .animated : .immediate)
            if applied.contentLanded { feeder.contentLanded(window) }
        }
        for windowID in transactions.takeAbandonedContent(nowNs: nowNs) {
            if let window = server.window(id: windowID) { feeder.contentLanded(window) }
        }
        xwaylandDriver.placeWindows()
        feeder.flush()
    }

    /// The outputs composing at the latch sampled their frames: the content
    /// they latched is active for the refresh, so its FIFO barriers clear,
    /// and the updates they held apply for the next frame.
    func finishContentLatch(nowNs: UInt64, targets: [UInt64: UInt64]) {
        compositor.finishContentLatch(ContentLatch(nowNs: nowNs, targets: targets))
    }
}

// Keep bind-time effects identical when tests and benchmarks advertise a subset.

@MainActor
extension WlCompositor {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            // Version 7 adds get_release. Registration clamps to the loaded library.
            WlCompositorServer.global(
                implementation: self, advertisedVersion: 7))
    }
}

@MainActor
extension WlSeat {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            WlSeatServer.global(
                implementation: self,
                advertisedVersion: 9,
                owner: { seat, handle in
                    SeatBinding(resource: handle, seat: seat)
                },
                installed: { seat, _, handle in
                    seat.registerSeatResource(handle)
                    if handle.supportsName {
                        handle.sendName(name: "seat0")
                    }
                    handle.sendCapabilities(
                        capabilities: WlSeatCapability(
                            rawValue: seat.capabilities))
                }))
        router.addGlobal(
            ZwpKeyboardShortcutsInhibitManagerV1Server.global(
                implementation: self))
    }
}

@MainActor
extension ScreencopyManager {
    func register(in router: BitmeadowWaylandRouter) {
        router.addGlobal(
            ZwlrScreencopyManagerV1Server.global(
                implementation: self, advertisedVersion: 3,
                owner: { manager, _ in ScreencopyBinding(manager: manager) }))
    }
}

@MainActor
extension WlOutput {
    @discardableResult
    func register(in router: BitmeadowWaylandRouter) -> Bool {
        installGlobal(
            router.addGlobal(
                WlOutputServer.global(
                    implementation: self,
                    advertisedVersion: 4,
                    owner: { output, handle in
                        WlOutputBinding(resource: handle, output: output)
                    },
                    installed: { output, _, handle in
                        output.resourceInstalled(handle)
                    })))
    }
}
