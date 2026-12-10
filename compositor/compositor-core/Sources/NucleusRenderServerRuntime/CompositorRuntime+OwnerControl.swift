internal import NucleusConfig
internal import NucleusSessionProtocol

extension CompositorRuntime {
    func publishControlReadiness() {
        try? controlChannel.send(
            RenderServerControlPublication(
                result: .ready,
                ownerEpoch: controlEpoch,
                configurationEpoch: configurationEpoch,
                appliedConfigurationGeneration: configurationGeneration,
                version: controlVersion))
    }

    func receiveControlRequest() {
        do {
            let envelope = try controlChannel.receive(
                RenderServerControlRequestEnvelope.self)
            guard envelope.protocolVersion == SessionProtocolVersion.current
            else {
                try sendControlResult(
                    requestID: envelope.requestID,
                    result: .rejected,
                    failureCode: .invalidRequest,
                    rejection: "unsupported owner protocol version")
                return
            }
            switch envelope.request {
            case .version:
                try sendControlResult(
                    requestID: envelope.requestID,
                    result: .completed,
                    version: controlVersion)
            case .outputs:
                try sendControlResult(
                    requestID: envelope.requestID,
                    result: .completed,
                    outputs: connectedControlOutputs())
            case .activeBindings:
                try sendControlResult(
                    requestID: envelope.requestID,
                    result: .completed,
                    activeBindings: liveConfiguration.binds)
            case .action(let action):
                performControlAction(action)
                try sendControlResult(
                    requestID: envelope.requestID,
                    result: .completed)
            }
        } catch {
            logRuntime("control service request failed")
        }
    }

    /// The render desktop.server's version and the device it renders on, which
    /// `nucleus msg version` reports as session evidence.
    private var controlVersion: String {
        let device = desktop.backend.renderDeviceDescription ?? "no render device"
        return "nucleus-render-desktop.server 1; \(device)"
    }

    /// Every connected output, enabled or not, as its state stands.
    private func connectedControlOutputs() -> [RenderServerOutputSnapshot] {
        desktop.outputs.states.map { state in
            let rect = state.logicalRect
            return RenderServerOutputSnapshot(
                id: state.id,
                name: state.name,
                width: UInt32(max(0, Int(rect.width.rounded()))),
                height: UInt32(max(0, Int(rect.height.rounded()))),
                refreshMillihertz: Self.millihertz(fromIntervalNs: state.refreshIntervalNs),
                scale: state.fractionalScale,
                x: Int32(rect.x.rounded()),
                y: Int32(rect.y.rounded()),
                enabled: state.enabled,
                color: state.color.summary,
                colorProfileError: desktop.outputs.colorProfileFailure(of: state.id)?.description)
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

    private func sendControlResult(
        requestID: OwnerControlRequestID,
        result: OwnerControlResult,
        version: String? = nil,
        outputs: [RenderServerOutputSnapshot]? = nil,
        activeBindings: [KeyBind]? = nil,
        failureCode: OwnerControlFailureCode? = nil,
        rejection: String? = nil
    ) throws {
        try controlChannel.send(
            RenderServerControlPublication(
                requestID: requestID,
                result: result,
                ownerEpoch: controlEpoch,
                configurationEpoch: configurationEpoch,
                appliedConfigurationGeneration: configurationGeneration,
                version: version,
                outputs: outputs,
                activeBindings: activeBindings,
                failureCode: failureCode,
                rejection: rejection))
    }
}
