import Glibc
internal import NucleusCompositorRendererLinux
internal import NucleusCompositorServer
internal import NucleusConfig
internal import NucleusControlProtocol
import NucleusFoundation
import NucleusRenderer

/// The compositor's end of the session's control channel: requests the
/// session routes here, and the events its watchers subscribe to. Nothing
/// here blocks the compositor: a send that would block drops events, and the
/// session ends its watchers' streams.
extension CompositorRuntime {
    func publishControlReadiness() {
        _ = controlChannel.makeSendsNonblocking()
        sendControl(
            .ready(
                version: controlVersion,
                appliedConfigurationGeneration: configurationGeneration.rawValue))
    }

    func receiveControlRequest() {
        let message: CompositorControlInbound
        do {
            message = try controlChannel.receive(CompositorControlInbound.self).value
        } catch {
            logRuntime("control: request failed: \(error)")
            return
        }
        switch message {
        case .subscribe(let watch):
            // Events made under the old subscription go first, so every
            // event after the acknowledgement matches the new one.
            publishControlEvents()
            desktop.observation.subscription = watch
            sendControl(.subscribed(watch))
        case .request(let id, let request):
            answer(request, id: id)
        }
    }

    /// Send what the observation made ready since the last turn.
    func publishControlEvents() {
        guard desktop.observation.subscription != nil else { return }
        let events = desktop.observation.takeEvents()
        guard !events.isEmpty else { return }
        if !sendControl(.events(events)) {
            desktop.observation.subscription = nil
            sendControl(.eventsLost)
        }
    }

    /// Send `message` without blocking; whether the session took it.
    @discardableResult
    func sendControl(_ message: CompositorControlOutbound, descriptors: [Int32] = []) -> Bool {
        do {
            try controlChannel.send(message, descriptors: descriptors)
            return true
        } catch {
            logRuntime("control: send failed: \(error)")
            return false
        }
    }

    private func answer(_ request: ControlRequest, id: UInt64) {
        switch request {
        case .outputs:
            respond(
                id,
                .outputs(
                    ControlOutputSnapshot(
                        outputs: connectedControlOutputs(),
                        appliedConfigurationGeneration: configurationGeneration.rawValue)))
        case .binds:
            respond(
                id,
                .binds(
                    ControlBindingSnapshot(
                        binds: liveConfiguration.binds,
                        appliedConfigurationGeneration: configurationGeneration.rawValue)))
        case .action(let action):
            performControlAction(action)
            respond(id, .completed)
        case .activateWindow(let window):
            if desktop.wayland.activateWindow(window) {
                desktop.frameDemand.requestFrame()
                respond(id, .completed)
            } else {
                respond(
                    id,
                    .error(ControlFailure(code: .rejected, message: "no window \(window)")))
            }
        case .windows:
            respond(id, .windows(desktop.observation.controlWindows))
        case .frames:
            respond(id, .frames(desktop.observation.controlFrames))
        case .capture(let capture):
            beginCapture(capture, id: id)
        case .version, .configuration, .reloadConfiguration, .validateConfiguration,
            .replaceConfiguration, .exportConfiguration, .watch, .launch:
            respond(
                id,
                .error(
                    ControlFailure(
                        code: .invalidRequest,
                        message: "the compositor does not answer this request")))
        }
    }

    private func respond(_ id: UInt64, _ response: ControlResponse, descriptors: [Int32] = []) {
        sendControl(.response(id: id, response), descriptors: descriptors)
    }

    private func beginCapture(_ capture: ControlCaptureRequest, id: UInt64) {
        let output = capture.output
        let unavailable = ControlResponse.error(
            ControlFailure(
                code: .rejected,
                message: "output \(output.rawValue) has no \(capture.source.rawValue) capture"))
        let started: Bool
        switch capture.source {
        case .composited:
            // The composition the output makes next, so the capture shows
            // what the desktop held when it was asked for.
            started = desktop.afterNextComposition(of: output.rawValue) { [weak self] in
                guard let self else { return }
                let reading = self.desktop.backend.captureComposited(outputID: output.rawValue) {
                    [weak self] pixels in
                    guard let self else { return }
                    guard let pixels else { return self.respond(id, unavailable) }
                    self.deliverCapture(
                        id: id,
                        ControlCapture(
                            output: output, source: .composited, width: UInt32(pixels.width),
                            height: UInt32(pixels.height), stride: UInt32(pixels.width * 4),
                            format: "ARGB8888"),
                        pixels: pixels.pixels)
                }
                if !reading { self.respond(id, unavailable) }
            }
        case .writeback:
            started = desktop.backend.captureScannedOut(outputID: output.rawValue) {
                [weak self] frame in
                guard let self else { return }
                guard let frame else { return self.respond(id, unavailable) }
                self.deliverCapture(
                    id: id,
                    ControlCapture(
                        output: output, source: .writeback, width: frame.width,
                        height: frame.height, stride: frame.stride, format: "XRGB8888"),
                    pixels: frame.pixels)
            }
        }
        guard started else { return respond(id, unavailable) }
        // A writeback rides the output's next commit, which an idle output
        // would never make.
        if capture.source == .writeback {
            desktop.server.layout.display(id: output.rawValue)?.requestRedraw(.screencopy)
        }
    }

    /// Answer with `capture`, its pixels in a sealed memfd.
    private func deliverCapture(id: UInt64, _ capture: ControlCapture, pixels: [UInt8]) {
        guard let memory = Self.sealedMemory(pixels) else {
            return respond(
                id,
                .error(
                    ControlFailure(code: .internalTransport, message: "no memory for the capture")))
        }
        respond(id, .capture(capture), descriptors: [memory])
        close(memory)
    }

    /// A memfd holding `bytes`, sealed against every change.
    private static func sealedMemory(_ bytes: [UInt8]) -> Int32? {
        let descriptor = unsafe memfd_create(
            "nucleus-capture", UInt32(MFD_CLOEXEC | MFD_ALLOW_SEALING))
        guard descriptor >= 0 else { return nil }
        var written = 0
        while written < bytes.count {
            let result = bytes.withUnsafeBytes {
                unsafe write(descriptor, $0.baseAddress! + written, bytes.count - written)
            }
            guard result > 0 else {
                close(descriptor)
                return nil
            }
            written += result
        }
        // F_SEAL_SEAL | F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE
        guard fcntl(descriptor, F_ADD_SEALS, Int32(0x1 | 0x2 | 0x4 | 0x8)) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// The render server's version and the device it renders on, which
    /// `nucleus msg version` reports as session evidence.
    private var controlVersion: String {
        let device = desktop.backend.renderDeviceDescription ?? "no render device"
        return "nucleus-render-server 1; \(device)"
    }

    /// Every connected output, enabled or not, as its state stands.
    private func connectedControlOutputs() -> [ControlOutput] {
        desktop.outputs.states.map { state in
            let rect = state.logicalRect
            return ControlOutput(
                id: OutputID(rawValue: state.id),
                name: state.name,
                width: UInt32(max(0, Int(rect.width.rounded()))),
                height: UInt32(max(0, Int(rect.height.rounded()))),
                refreshMillihertz: Self.millihertz(fromIntervalNs: state.refreshIntervalNs),
                scale: state.fractionalScale,
                x: Int32(rect.x.rounded()),
                y: Int32(rect.y.rounded()),
                enabled: state.enabled,
                color: state.color.summary,
                colorProfileError: desktop.outputs.colorProfileFailure(of: state.id)?.description,
                mode: ControlOutputMode(state.mode),
                customMode: state.customMode,
                modes: state.modes.map(ControlOutputMode.init),
                modeError: desktop.outputs.modeFailure(of: state.id)?.description,
                adaptiveSyncCapable: state.adaptiveSyncCapable)
        }
    }

    static func millihertz(fromIntervalNs interval: UInt64) -> UInt32 {
        guard interval > 0 else { return 0 }
        let value = 1_000_000_000_000 / interval
        return UInt32(min(value, UInt64(UInt32.max)))
    }

    private func performControlAction(_ action: BindAction) {
        if action.runtimeOwner == .shell,
            action != .showWindowMenu
        {
            publishControlShellAction(action)
            return
        }
        switch policyServices.bindings.perform(action) {
        case .pass, .consume:
            break
        case .deferred(let deferred):
            desktop.wayland.executeDeferredAction(
                kind: deferred.kind.rawValue,
                configurationIndex: deferred.configurationIndex,
                value: deferred.value)
            desktop.frameDemand.requestFrame()
        }
    }
}

extension ControlOutputMode {
    init(_ mode: DisplayMode) {
        self.init(
            width: mode.pixelWidth, height: mode.pixelHeight, refreshMillihertz: mode.refreshMhz)
    }
}
