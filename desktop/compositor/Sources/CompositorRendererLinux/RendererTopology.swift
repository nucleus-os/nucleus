import CompositorDrmC
import Glibc
internal import Renderer

extension DRMScanoutPresenter {
    /// The bindings that show the attached outputs, by output.
    package var bindingGenerations: [UInt64: UInt64] { outputs.mapValues(\.generation) }

    /// Discover and globally allocate the connected outputs without mutating live
    /// KMS bindings. The composition root applies this immutable proposal.
    package func proposeTopology() -> OutputTopologyProposal? {
        guard state.admitsChanges else { return nil }
        let fd = device.fileDescriptor
        guard
            DrmCapabilities.enableAtomicModesetting(
                fd: fd)
        else {
            rendererDrmLog.error(
                "failed to enable universal planes/atomic modesetting errno=\(rendererErrno())")
            return nil
        }
        let generation = nextTopologyGeneration
        nextTopologyGeneration += 1
        guard let inventory = DrmTopologyDiscovery.scan(fd: fd, generation: generation) else {
            rendererDrmLog.error(
                "whole-device topology discovery failed errno=\(rendererErrno())")
            return nil
        }
        let plan = DrmTopologyPlanner.plan(inventory, preserving: appliedTopology)
        for diagnostic in plan.diagnostics {
            rendererDrmLog.info(diagnostic)
        }
        pendingTopology = (inventory, plan)

        var proposed: [ConnectedOutput] = []
        for assignment in plan.snapshot.assignments {
            let connectorID = assignment.connectorID.rawValue
            guard
                let connector = inventory.connectors.first(
                    where: {
                        $0.connectorID == assignment.connectorID
                    })
            else { continue }
            rendererDrmLog.info(
                "connector \(connectorID): proposed mode "
                    + "\(assignment.mode.hdisplay)x\(assignment.mode.vdisplay)@"
                    + "\(Double(assignment.mode.refreshMilliHz) / 1_000.0)Hz")
            let outputID = UInt64(connectorID)
            proposed.append(
                ConnectedOutput(
                    topologyGeneration: generation,
                    id: outputID,
                    name: connector.description.name,
                    make: connector.description.make,
                    model: connector.description.model,
                    serial: connector.description.serial,
                    colorFacts: connector.description.color,
                    preferredMode: assignment.mode.connectorMode,
                    modes: Self.listedModes(connector.modes),
                    physicalWidthMM:
                        connector.physicalSizeMM.widthMM,
                    physicalHeightMM:
                        connector.physicalSizeMM.heightMM,
                    adaptiveSyncCapable: connector.vrrCapable,
                    crtcID: assignment.crtcID.rawValue,
                    primaryPlaneID:
                        assignment.primaryPlaneID.rawValue,
                    cursorPlaneID:
                        assignment.cursorPlaneID?.rawValue ?? 0,
                    driven: outputs[outputID]?.isStale == false))
        }
        return OutputTopologyProposal(
            generation: generation, outputs: proposed)
    }

    /// The timings `modes` list, once each, largest and fastest first.
    private static func listedModes(_ modes: [DrmModeInfo]) -> [ConnectorMode] {
        var seen: Set<ConnectorMode> = []
        return modes.filter(\.isProgressive).map(\.connectorMode)
            .filter { seen.insert($0).inserted }
            .sorted {
                let area0 = UInt64($0.pixelWidth) * UInt64($0.pixelHeight)
                let area1 = UInt64($1.pixelWidth) * UInt64($1.pixelHeight)
                if area0 != area1 { return area0 > area1 }
                if $0.pixelWidth != $1.pixelWidth { return $0.pixelWidth > $1.pixelWidth }
                return $0.refreshMhz > $1.refreshMhz
            }
    }

    /// The proposal `generation`, while it is the pending one and its outputs
    /// can attach.
    @discardableResult
    private func requireProposal(
        _ generation: UInt64
    ) throws(OutputAttachFailure) -> (
        inventory: DrmTopologyInventory, result: DrmTopologyPlanningResult
    ) {
        guard state.admitsChanges else { throw .backendInactive }
        guard let pendingTopology,
            pendingTopology.result.snapshot.generation == generation
        else { throw .staleProposal }
        return pendingTopology
    }

    /// What to ask the display for a new binding of `proposed`, an output of
    /// the pending proposal, driven as `attachment` says.
    private func bindingRequest(
        _ proposed: ConnectedOutput, _ attachment: OutputAttachment
    ) throws(OutputAttachFailure) -> BindingRequest {
        let pendingTopology = try requireProposal(proposed.topologyGeneration)
        guard
            let assignment =
                pendingTopology.result.snapshot.assignments.first(
                    where: {
                        UInt64($0.connectorID.rawValue)
                            == proposed.id
                            && $0.crtcID.rawValue
                                == proposed.crtcID
                            && $0.primaryPlaneID.rawValue
                                == proposed.primaryPlaneID
                            && ($0.cursorPlaneID?.rawValue ?? 0)
                                == proposed.cursorPlaneID
                    }),
            let connector =
                pendingTopology.inventory.connectors.first(
                    where: {
                        $0.connectorID
                            == assignment.connectorID
                    })
        else {
            throw .staleProposal
        }
        let mode: DrmModeInfo
        switch attachment.mode {
        case .listed(let listed):
            // Among duplicates of one timing the driver's preferred wins.
            guard
                let found = connector.modes.filter({
                    $0.isProgressive && $0.connectorMode == listed
                })
                .max(by: { !$0.isPreferred && $1.isPreferred })
            else { throw .modeRejected }
            mode = found
        case .custom(let timing):
            mode = timing.modeInfo
        }
        let generation = nextBindingGeneration
        nextBindingGeneration += 1
        return BindingRequest(
            outputID: proposed.id, generation: generation, assignment: assignment, mode: mode,
            vrrCapable: connector.vrrCapable, attachment: attachment)
    }

    package func commitTopology(generation: UInt64, appliedOutputIDs: Set<UInt64>) {
        guard state.admitsChanges, let pendingTopology,
            pendingTopology.result.snapshot.generation == generation
        else { return }
        let applied = OutputTopologySnapshot(
            generation: generation,
            assignments:
                pendingTopology.result.snapshot.assignments.filter {
                    appliedOutputIDs.contains(
                        UInt64($0.connectorID.rawValue))
                })
        appliedTopology = applied
        state = .active
        self.pendingTopology = nil
        rendererDrmLog.info(
            "applied outputs=\(appliedOutputIDs.count)")
    }

    // The display makes a binding and the renderer its buffers, each on its
    // own thread, and meanwhile the session may pause or an output take one
    // more frame. So each step that follows an answer checks again that the
    // change may go ahead, and the display refuses what a pause overtook. The
    // topology owner asks for one change at a time.

    /// A replacement ready to apply: the pipeline and the buffers it scans
    /// out. Until `install`, the applied binding, its scanout owners and the
    /// renderer's geometry are untouched.
    private struct PreparedOutput {
        let binding: PreparedBinding
        let buffers: PreparedScanoutBuffers
        let attachment: OutputAttachment

        func shown(drawn: SyncFile? = nil) -> DeviceModeset.Shown {
            .init(
                outputID: binding.outputID, generation: binding.generation,
                buffer: buffers.first, drawn: drawn)
        }
    }

    private func prepare(
        _ proposed: ConnectedOutput, _ attachment: OutputAttachment, modifier: UInt64? = nil
    ) async throws(OutputAttachFailure) -> PreparedOutput {
        let request = try bindingRequest(proposed, attachment)
        let binding = try await display.run { display throws(OutputAttachFailure) in
            try display.prepare(request)
        }
        guard let binding else { throw .backendInactive }
        let wanted = ScanoutBufferRequest(
            outputID: binding.outputID, generation: binding.generation, planes: binding.planes,
            width: binding.width, height: binding.height,
            color: attachment.color, modifier: modifier)
        let buffers = try await renderer.run { frames throws(OutputAttachFailure) in
            try frames.prepareBuffers(wanted)
        }
        guard let buffers else { throw .backendInactive }
        return PreparedOutput(binding: binding, buffers: buffers, attachment: attachment)
    }

    /// Let go of everything prepared that no output took, but the bindings
    /// `kept` and their buffers.
    private func discardPrepared(keeping kept: Set<UInt64> = []) {
        display.post { $0.discardPrepared(keeping: kept) }
        renderer.post { $0.discardPrepared(keeping: kept) }
    }

    /// Attach one output of the current proposal, whose first frame is its
    /// modeset.
    package func attach(
        _ proposed: ConnectedOutput, _ attachment: OutputAttachment
    ) async throws(OutputAttachFailure) {
        defer { discardPrepared() }
        let prepared = try await prepare(proposed, attachment)
        let generation = prepared.binding.generation
        let attached: Void? = try await display.run { display throws(OutputAttachFailure) in
            try display.attach(generation)
        }
        guard attached != nil else { throw .backendInactive }
        // A pause that began meanwhile retires the binding, so the output has
        // none.
        try requireProposal(proposed.topologyGeneration)
        install(prepared.binding, prepared.buffers, attachment)
    }

    /// Validate the complete set of physical changes on this device, and
    /// apply it with one modeset unless `testing`.
    package func configure(
        _ changes: OutputDeviceChanges, testing: Bool
    ) async -> RendererRetirementResult {
        if let refusal = refusal(of: changes, testing: testing) { return refusal }
        defer { discardPrepared() }
        if !changes.retiring.isEmpty {
            let selected: [PreparedOutput]
            switch await select(changes, testing: testing) {
            case .failure(let refusal): return refusal.result
            case .success(let outputs): selected = outputs
            }
            if testing { return .complete }
            // Only the real modeset initializes the selected buffers.
            var modeset = DeviceModeset(disabled: changes.disable)
            for output in selected {
                let buffers = output.buffers
                guard let drawn = await renderer.run({ $0.drawBlack(into: buffers) }) ?? nil
                else { return .failed }
                modeset.shown.append(output.shown(drawn: drawn))
            }
            if let refusal = refusal(of: changes, testing: false) { return refusal }
            let applied = await display.run { [modeset] in $0.apply(modeset) } ?? .failed
            guard applied == .complete else { return applied }
            for outputID in changes.retiring { forget(outputID) }
            // A pause that began meanwhile retires the new bindings.
            guard isCurrent(changes) else { return .failed }
            for output in selected {
                install(output.binding, output.buffers, output.attachment)
            }
        }
        if !testing {
            for update in changes.adjust {
                let applied = reconfigure(update.output.id, update.attachment)
                precondition(applied)
            }
        }
        return .complete
    }

    /// Whether `changes` were made for the outputs as they are.
    private func isCurrent(_ changes: OutputDeviceChanges) -> Bool {
        state.admitsPresentation
            && pendingTopology?.result.snapshot.generation == changes.generation
            && changes.adjust.allSatisfy { outputs[$0.output.id]?.isStale == false }
    }

    /// What `changes` come to without touching the device, where they cannot
    /// go ahead now.
    private func refusal(
        of changes: OutputDeviceChanges, testing: Bool
    ) -> RendererRetirementResult? {
        guard isCurrent(changes) else { return .failed }
        let showing = changes.retiring.contains { outputs[$0]?.pipeline == .flying }
        return showing && !testing ? .draining : nil
    }

    private struct ChangeRefusal: Error {
        let result: RendererRetirementResult
    }

    /// Replacements for the outputs `changes` replaces, in layouts the device
    /// takes all together. They stay prepared.
    private func select(
        _ changes: OutputDeviceChanges, testing: Bool
    ) async -> Result<[PreparedOutput], ChangeRefusal> {
        var preferred: [PreparedOutput] = []
        for update in changes.replace {
            do {
                preferred.append(try await prepare(update.output, update.attachment))
            } catch {
                rendererDrmLog.error(
                    "output \(update.output.id): preparation failed: \(error)")
                return .failure(ChangeRefusal(result: .failed))
            }
        }
        let modifiers = Dictionary(
            uniqueKeysWithValues: preferred.map { output in
                let chosen = output.buffers.first.buffer.modifier
                return (
                    output.binding.outputID, output.buffers.layouts.filter { $0 != chosen }
                )
            })
        let kept = Set(preferred.map(\.binding.generation))
        for layouts in DeviceLayoutSearch(modifiers: modifiers, overlays: []) {
            let outputs = await replacements(changes.replace, in: layouts, or: preferred)
            if let refusal = refusal(of: changes, testing: testing) {
                return .failure(ChangeRefusal(result: refusal))
            }
            if let outputs {
                let modeset = DeviceModeset(
                    disabled: changes.disable, shown: outputs.map { $0.shown() })
                if await display.run({ $0.takes(modeset) }) == true { return .success(outputs) }
            }
            discardPrepared(keeping: kept)
        }
        return .failure(ChangeRefusal(result: .failed))
    }

    /// `updates` as `layouts` has them: each prepared anew in the layout it
    /// names, else as `preferred`. Nil when one cannot be.
    private func replacements(
        _ updates: [OutputDeviceChanges.Update],
        in layouts: [UInt64: DeviceLayoutSearch.Layout], or preferred: [PreparedOutput]
    ) async -> [PreparedOutput]? {
        var outputs = preferred
        for (index, update) in updates.enumerated() {
            guard case .explicit(let modifier) = layouts[update.output.id] else { continue }
            rendererDrmLog.info(
                "output \(update.output.id): shared state rejected, testing modifier \(modifier)")
            guard
                let output = try? await prepare(
                    update.output, update.attachment, modifier: modifier)
            else { return nil }
            outputs[index] = output
        }
        return outputs
    }

    /// Retire a topology change set, all or none, without waiting for a flip.
    /// A draining set is retried once the display's flips drained.
    package func retireOutputs(_ outputIDs: Set<UInt64>) async -> RendererRetirementResult {
        let result = await display.run { $0.retire(outputIDs) } ?? .complete
        if result == .complete {
            for (outputID, output) in outputs where output.isStale || outputIDs.contains(outputID) {
                forget(outputID)
            }
        }
        return result
    }
}
