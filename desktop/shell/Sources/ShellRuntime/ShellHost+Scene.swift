import AppHostBundle
import Layers
import LinuxAccessibility
import LinuxEnvironment
import LinuxReactor
import RenderHost
import ShellAuth
internal import ShellServices
import TextBackend
internal import BitmeadowUI
import UIEmbedder
import BitmeadowWindowClientContracts
internal import WindowClientInput
import WindowClientPasteboard
internal import WindowClientRender
internal import BitmeadowWindowClientWayland

@MainActor
extension ShellHost {
    // MARK: - Render context

    func setupRenderContext(environment: UIEnvironment) {
        // Native WindowScene publication commits into the runtime-owned store.
        do {
            let commitSink = RenderCommitSink(
                store: retainedStore,
                resourceHost: resourceHost,
                runtimeHost: hostBundle.layersHost)
            let services = UIHostServices(
                textSystem: textSystem,
                pasteboard: Pasteboard(
                    adapter: UnavailablePasteboardAdapter()),
                imageSourceResolver: ImageSourceResolver { [iconSourceResolver] query in
                    guard case .icon(let name, let theme) = query.source else { return nil }
                    return await iconSourceResolver.resolve(
                        name: name, theme: theme,
                        pixelSize: max(query.targetPixelWidth, query.targetPixelHeight))
                },
                externalImages: engine.externalImages,
                diagnosticSink: { diagnostic in
                    Self.log.error("shell UI service failure: \(diagnostic)")
                })
            let nativePublicationContext = try WindowScenePublicationContext(
                commitSink: commitSink,
                services: services,
                environment: environment
            )
            self.nativePublicationContext = nativePublicationContext
        } catch {
            Self.log.error("shell: failed to build render context: \(error)")
        }
    }

    func setupEnvironment() -> UIEnvironment {
        let adapter = PortalEnvironmentAdapter()
        adapter.onChange = { [weak self] environment in
            guard let self, let nativePublicationContext else { return }
            nativePublicationContext.semanticContext.updateEnvironment(
                environment)
            requestRender()
        }
        let initial = adapter.start()
        environmentAdapter = adapter
        return initial
    }

    // MARK: - Input

    func setupInput() {
        guard let nativePublicationContext else {
            Self.log.warning("shell: native scene publication context is unavailable")
            return
        }
        let scene = nativePublicationContext.makeWindowScene(windows: [])
        scene.transition(to: .active)
        let seat = BitmeadowDesktopSeat(client: client)
        if seat == nil {
            // A seatless session (no input devices) is legitimate; the shell
            // still renders.
            Self.log.warning("shell: no wl_seat available; running without input")
        }
        inputScene = scene
        scene.setFrameRequestHandler { [weak self] in
            self?.frameRequested()
        }
        self.seat = seat
        configurePasteboard(for: seat)
        // Where the two cursor vocabularies meet. BitmeadowUI decides *which*
        // cursor from the tracking areas under the pointer; the seat asks the
        // compositor for it. Neither layer knows the other's spelling.
        scene.onCursorChange = { [weak seat] cursor in
            seat?.setCursor(BitmeadowDesktopInputRouter.cursorShape(for: cursor))
        }
        let router = BitmeadowDesktopInputRouter(seat: seat, client: client)
        router.onSurfaceWillUnregister = { [weak self] surfaceID in
            self?.dragDropAdapter?.surfaceWillClose(surfaceID)
        }
        inputRouter = router
        let surfaceRegistry = NativeSurfaceRegistry(
            engine: engine,
            scene: scene,
            publicationContext: nativePublicationContext,
            inputRouter: router,
            didChange: { [weak self] in
                self?.requestRender()
            })
        self.surfaceRegistry = surfaceRegistry
        configureDragDrop(for: seat)
        setupAccessibility(scene: scene)
        // PAM runs in a helper process, never in this address space: a module
        // that crashes or calls `exit()` would otherwise take the locker with it,
        // and a dead locker leaves the session blank and locked for good.
        let authenticator = PamAuthenticator(
            pollSetDidChange: { [weak reactor] in reactor?.wake() })
        self.authenticator = authenticator
        let controller = ShellLockController(
            client: client,
            publicationContext: nativePublicationContext,
            surfaceRegistry: surfaceRegistry
        )
        controller.authenticator = authenticator
        controller.onRefused = { [weak self] in
            // Another client's lock screen shows, and nothing of the shell's.
            guard let self, startsLocked else { return }
            reportReady()
        }
        lockController = controller
    }

    func waylandGlobalChanged(_ kind: BitmeadowDesktopCapabilityKind) {
        switch kind {
        case .dataControl:
            configurePasteboard(for: seat)
        case .dataDevice:
            configureDragDrop(for: seat)
        case .seat:
            dragDropAdapter?.shutdown()
            dragDropAdapter = nil
            let replacement = BitmeadowDesktopSeat(client: client)
            seat = replacement
            inputRouter?.replaceSeat(replacement, client: client)
            inputScene?.onCursorChange = { [weak replacement] cursor in
                replacement?.setCursor(BitmeadowDesktopInputRouter.cursorShape(for: cursor))
            }
            configurePasteboard(for: replacement)
            configureDragDrop(for: replacement)
            configureIdleNotification()
        case .idleNotification:
            configureIdleNotification()
        default:
            break
        }
    }

    func configurePasteboard(for seat: BitmeadowDesktopSeat?) {
        guard let nativePublicationContext else { return }
        let pasteboard = nativePublicationContext.semanticContext
            .services.pasteboard
        guard let seat,
            let adapter = BitmeadowDesktopPasteboardAdapter(
                client: client,
                seat: seat,
                pollSetDidChange: { [weak reactor] in reactor?.wake() },
                diagnosticHandler: { [weak pasteboard] operation, failure in
                    pasteboard?.reportAdapterFailure(
                        failure,
                        operation: operation)
                })
        else {
            pasteboard.replaceAdapter(UnavailablePasteboardAdapter())
            pasteboardAdapter = nil
            return
        }
        pasteboard.replaceAdapter(adapter)
        pasteboardAdapter = adapter
    }

    func configureDragDrop(for seat: BitmeadowDesktopSeat?) {
        dragDropAdapter?.shutdown()
        dragDropAdapter = nil
        guard let seat, let router = inputRouter else { return }
        dragDropAdapter = BitmeadowDesktopDragDropAdapter(
            client: client,
            seat: seat,
            destinationResolver: { [weak router] surfaceID, location in
                router?.dragDestination(
                    forSurface: surfaceID,
                    location: location)
            },
            pollSetDidChange: { [weak reactor] in reactor?.wake() },
            diagnosticHandler: { operation, message in
                Self.log.error(
                    "shell: drag \(operation) failed: \(message)")
            })
    }

    func setupAccessibility(scene: WindowScene) {
        let adapter = AtSPIService(applicationName: "Bitmeadow Shell")
        adapter.diagnosticHandler = { failure, generation in
            Self.log.error(
                "shell: AT-SPI generation \(generation) "
                    + "\(failure.operation) failed (\(failure.code))"
                    + (failure.detail.map { ": \($0)" } ?? ""))
        }
        let bridge = AtSPIBridge(scene: scene, service: adapter)
        adapter.onAction = { [weak self, weak bridge] request in
            let handled = bridge?.perform(request) ?? false
            if handled {
                self?.requestRender()
            }
            return handled
        }
        accessibilityAdapter = adapter
        accessibilityBridge = bridge
        _ = bridge.publish()
    }
}
