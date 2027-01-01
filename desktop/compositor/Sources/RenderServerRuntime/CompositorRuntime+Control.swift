import Glibc
internal import CompositorRendererLinux
internal import CompositorServer
internal import BitmeadowConfig
internal import ControlProtocol
import BitmeadowPresentation
import Renderer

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
        case .stopRecording(let id):
            recordings.removeValue(forKey: id)?.stop()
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

    /// Tell the supervisor when the session locks or unlocks. A channel with
    /// no room gets it on a later turn.
    func publishSessionLock() {
        let locked = desktop.wayland.isSessionLocked
        guard locked != reportedSessionLock, sendControl(.sessionLocked(locked)) else { return }
        reportedSessionLock = locked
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
        case .record(let record):
            beginRecording(record, id: id)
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
            if let refusal = beginCompositedCapture(of: output, id: id) {
                return respond(
                    id,
                    .error(
                        ControlFailure(
                            code: .rejected,
                            message:
                                "output \(output.rawValue) has no composited capture: \(refusal)")
                    ))
            }
            started = true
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

    /// Copy `output`'s next frame into a memfd the copy writes off the main
    /// actor, then answer with it sealed and the presentation that showed it.
    /// Nil once the copy is asked for, or why it could not be.
    private func beginCompositedCapture(of output: OutputID, id: UInt64) -> String? {
        guard let state = desktop.outputs.states.first(where: { $0.id == output.rawValue }) else {
            return "no such output"
        }
        guard let width = UInt32(exactly: state.pixelSize.width),
            let height = UInt32(exactly: state.pixelSize.height), width > 0, height > 0
        else { return "no mode" }
        let stride = Int(width) * 4
        guard let memory = Self.memory(byteCount: stride * Int(height)) else {
            return "no memory for the capture"
        }
        let copy = desktop.wayland.copyFrame(
            RenderFrameCopy(
                outputID: output.rawValue, width: width, height: height,
                destination: .memory(memory, offset: 0, stride: stride))
        ) { [weak self] delivered in
            guard let self else { return }
            guard let delivered else {
                return self.respond(
                    id,
                    .error(
                        ControlFailure(
                            code: .rejected,
                            message: "the copy of output \(output.rawValue)'s frame failed")))
            }
            guard Self.seal(memory) else {
                return self.respond(
                    id,
                    .error(
                        ControlFailure(
                            code: .internalTransport, message: "could not seal the capture")))
            }
            var presentation: ControlPresentation?
            if let shown = delivered.presentation {
                presentation = ControlPresentation(
                    output: output, sequence: shown.sequence,
                    presentationNanoseconds: shown.presentationNs)
            }
            self.respond(
                id,
                .capture(
                    ControlCapture(
                        output: output, source: .composited, width: width, height: height,
                        stride: UInt32(stride), format: "ARGB8888", presentation: presentation,
                        directScanout: delivered.directScanout)),
                descriptors: [memory.rawValue])
        }
        return copy == nil ? "no renderer" : nil
    }

    /// Answer with `capture`, its pixels in a sealed memfd.
    private func deliverCapture(id: UInt64, _ capture: ControlCapture, pixels: [UInt8]) {
        guard let memory = Self.memory(byteCount: pixels.count) else {
            return respond(
                id,
                .error(
                    ControlFailure(code: .internalTransport, message: "no memory for the capture")))
        }
        var written = 0
        while written < pixels.count {
            let result = pixels.withUnsafeBytes {
                unsafe write(memory.rawValue, $0.baseAddress! + written, pixels.count - written)
            }
            guard result > 0 else {
                return respond(
                    id,
                    .error(
                        ControlFailure(
                            code: .internalTransport, message: "no memory for the capture")))
            }
            written += result
        }
        guard Self.seal(memory) else {
            return respond(
                id,
                .error(
                    ControlFailure(code: .internalTransport, message: "no memory for the capture")))
        }
        respond(id, .capture(capture), descriptors: [memory.rawValue])
    }

    /// A sealable memfd of `byteCount` bytes.
    private static func memory(byteCount: Int) -> RenderDescriptor? {
        let descriptor = unsafe memfd_create(
            "bitmeadow-capture", UInt32(MFD_CLOEXEC | MFD_ALLOW_SEALING))
        guard descriptor >= 0 else { return nil }
        let memory = RenderDescriptor(adopting: descriptor)
        return ftruncate(descriptor, off_t(byteCount)) == 0 ? memory : nil
    }

    /// Seal `memory` against every change: F_SEAL_SEAL, F_SEAL_SHRINK,
    /// F_SEAL_GROW, and F_SEAL_WRITE. Writing needs every shared writable
    /// mapping gone, so the copy unmapped it first.
    private static func seal(_ memory: RenderDescriptor) -> Bool {
        fcntl(memory.rawValue, F_ADD_SEALS, Int32(0x1 | 0x2 | 0x4 | 0x8)) == 0
    }

    /// The render server's version and the device it renders on, which
    /// `nucomp msg version` reports as session evidence.
    private var controlVersion: String {
        let device = desktop.backend.renderDeviceDescription ?? "no render device"
        return "bitmeadow-render-server 1; \(device)"
    }

    /// Every connected output, enabled or not, as its state stands.
    private func connectedControlOutputs() -> [ControlOutput] {
        desktop.outputs.states.map { state in
            let rect = state.logicalRect
            var result = ControlOutput(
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
                hdrError: desktop.outputs.hdrFailure(of: state.id),
                mode: ControlOutputMode(state.mode),
                customMode: state.customMode,
                modes: state.modes.map(ControlOutputMode.init),
                modeError: desktop.outputs.modeFailure(of: state.id)?.description,
                adaptiveSyncCapable: state.adaptiveSyncCapable)
            let requested = desktop.outputs.requestedFeatures(state.id)
            result.requestedHdr = requested.hdr
            result.requestedVrr = requested.vrr
            if state.enabled { result.path = desktop.observation.path(for: state.id) }
            return result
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
