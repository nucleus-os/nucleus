import CompositorDrmC
import Glibc
internal import Renderer

extension DRMScanoutPresenter {
    /// The bindings that show the attached outputs, by output.
    package var bindingGenerations: [UInt64: UInt64] { outputs.mapValues(\.generation) }

    /// Discover and globally allocate the connected outputs of every display
    /// device without mutating live KMS bindings. The probe reads each device
    /// that changed since it was last read, and each device plans its own
    /// connectors, CRTCs and planes from what it offered then: an open one
    /// as it was last read, a closed one as it offered when it closed or was
    /// last read closed, so its displays are proposed though it shows none.
    /// The proposal stands for all of them or for none. The composition root
    /// applies this immutable proposal.
    package func proposeTopology() async -> OutputTopologyProposal? {
        guard state.admitsChanges else { return nil }
        await readStaleDisplays()
        guard state.admitsChanges else { return nil }
        let generation = nextTopologyGeneration
        nextTopologyGeneration += 1
        var planned: [Int: (inventory: DrmTopologyInventory, result: DrmTopologyPlanningResult)] =
            [:]
        var sources: [(device: Int, path: String, inventory: DrmTopologyInventory)] = []
        for (device, presented) in displays.sorted(by: { $0.key < $1.key })
        where !presented.isGone {
            guard let inventory = presented.inventory else {
                rendererDrmLog.error("\(presented.path): its connectors could not be read")
                return nil
            }
            sources.append((device, presented.path, inventory))
        }
        var closed: [Int: Int] = [:]
        for (index, entry) in seatDisplays.enumerated() {
            seatDisplays[index].pendingTopology = nil
            guard let place = places[entry.path], displays[place] == nil,
                let inventory = entry.inventory, !inventory.connectors.isEmpty
            else { continue }
            closed[place] = index
            sources.append((place, entry.path, inventory))
        }
        var proposed: [ConnectedOutput] = []
        for (device, path, inventory) in sources.sorted(by: { $0.device < $1.device }) {
            let plan = DrmTopologyPlanner.plan(
                inventory, generation: generation,
                preserving: displays[device]?.appliedTopology)
            for diagnostic in plan.diagnostics {
                rendererDrmLog.info("\(path): \(diagnostic)")
            }
            if let index = closed[device] {
                seatDisplays[index].pendingTopology = (inventory, plan)
            } else {
                planned[device] = (inventory, plan)
            }
            for assignment in plan.snapshot.assignments {
                guard
                    let connector = inventory.connectors.first(where: {
                        $0.connectorID == assignment.connectorID
                    })
                else { continue }
                let connectorID = assignment.connectorID.rawValue
                rendererDrmLog.info(
                    "\(path) connector \(connectorID): proposed mode "
                        + "\(assignment.mode.hdisplay)x\(assignment.mode.vdisplay)@"
                        + "\(Double(assignment.mode.refreshMilliHz) / 1_000.0)Hz")
                let outputID = DeviceConnector(device: device, connector: connectorID).outputID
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
                        physicalWidthMM: connector.physicalSizeMM.widthMM,
                        physicalHeightMM: connector.physicalSizeMM.heightMM,
                        adaptiveSyncCapable: connector.vrrCapable,
                        crtcID: assignment.crtcID.rawValue,
                        primaryPlaneID: assignment.primaryPlaneID.rawValue,
                        cursorPlaneID: assignment.cursorPlaneID?.rawValue ?? 0,
                        driven: outputs[outputID]?.isStale == false))
            }
        }
        for place in displays.keys { displays[place]?.pendingTopology = planned[place] }
        return OutputTopologyProposal(generation: generation, outputs: proposed)
    }

    /// The open display devices that are not gone, which every topology
    /// change covers.
    private var presentDisplays: [(place: Int, display: PresentedDisplay)] {
        displays.filter { !$0.value.isGone }.sorted { $0.key < $1.key }
            .map { (place: $0.key, display: $0.value) }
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

    /// What `device` planned for the proposal `generation`, while that is the
    /// pending one and its outputs can attach.
    @discardableResult
    private func requireProposal(
        _ generation: UInt64, on device: Int
    ) throws(OutputAttachFailure) -> (
        inventory: DrmTopologyInventory, result: DrmTopologyPlanningResult
    ) {
        guard state.admitsChanges else { throw .backendInactive }
        guard let pendingTopology = displays[device]?.pendingTopology,
            pendingTopology.result.snapshot.generation == generation
        else { throw .staleProposal }
        return pendingTopology
    }

    /// What to ask the display for a new binding of `proposed`, an output of
    /// the pending proposal, driven as `attachment` says.
    private func bindingRequest(
        _ proposed: ConnectedOutput, _ attachment: OutputAttachment
    ) throws(OutputAttachFailure) -> BindingRequest {
        let output = DeviceConnector(outputID: proposed.id)
        let pendingTopology = try requireProposal(proposed.topologyGeneration, on: output.device)
        guard
            let assignment = pendingTopology.result.snapshot.assignments.first(where: {
                $0.connectorID.rawValue == output.connector
                    && $0.crtcID.rawValue == proposed.crtcID
                    && $0.primaryPlaneID.rawValue == proposed.primaryPlaneID
                    && ($0.cursorPlaneID?.rawValue ?? 0) == proposed.cursorPlaneID
            }),
            let connector = pendingTopology.inventory.connectors.first(where: {
                $0.connectorID == assignment.connectorID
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
        guard state.admitsChanges,
            presentDisplays.allSatisfy({
                $0.display.pendingTopology?.result.snapshot.generation == generation
            })
        else { return }
        for (device, presented) in presentDisplays {
            guard let pending = presented.pendingTopology else { continue }
            displays[device]?.appliedTopology = OutputTopologySnapshot(
                generation: generation,
                assignments: pending.result.snapshot.assignments.filter {
                    appliedOutputIDs.contains(
                        DeviceConnector(device: device, connector: $0.connectorID.rawValue)
                            .outputID)
                })
            displays[device]?.pendingTopology = nil
        }
        state = .active
        rendererDrmLog.info("applied outputs=\(appliedOutputIDs.count)")
    }

    // A display makes a binding and the renderer its buffers, each on its own
    // thread, and meanwhile the session may pause or an output take one more
    // frame. So each step that follows an answer checks again that the change
    // may go ahead, and the display refuses what a pause overtook. The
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
        let owner = display(of: proposed.id).display
        let binding = try await owner.run { display throws(OutputAttachFailure) in
            try display.prepare(request)
        }
        guard let binding else { throw .backendInactive }
        let wanted = ScanoutBufferRequest(
            outputID: binding.outputID, generation: binding.generation, planes: binding.planes,
            width: binding.width, height: binding.height,
            color: attachment.color, modifier: modifier)
        let buffers = try await renderer(of: proposed.id).run {
            frames throws(OutputAttachFailure) in
            try frames.prepareBuffers(wanted)
        }
        guard let buffers else { throw .backendInactive }
        return PreparedOutput(binding: binding, buffers: buffers, attachment: attachment)
    }

    /// Let go of everything prepared that no output took, but the bindings
    /// `kept` and their buffers.
    private func discardPrepared(keeping kept: Set<UInt64> = []) {
        for presented in displays.values {
            presented.display.post { $0.discardPrepared(keeping: kept) }
        }
        for renderer in renderers.values {
            renderer.owner.post { $0.discardPrepared(keeping: kept) }
        }
    }

    /// Attach one output of the current proposal, whose first frame is its
    /// modeset.
    package func attach(
        _ proposed: ConnectedOutput, _ attachment: OutputAttachment
    ) async throws(OutputAttachFailure) {
        defer { discardPrepared() }
        let device = DeviceConnector(outputID: proposed.id).device
        if displays[device] == nil { try await show(device, for: proposed.topologyGeneration) }
        let prepared = try await prepare(proposed, attachment)
        let generation = prepared.binding.generation
        let owner = display(of: proposed.id).display
        let attached: Void? = try await owner.run { display throws(OutputAttachFailure) in
            try display.attach(generation)
        }
        guard attached != nil else { throw .backendInactive }
        // A pause that began meanwhile retires the binding, so the output has
        // none.
        try requireProposal(
            proposed.topologyGeneration, on: DeviceConnector(outputID: proposed.id).device)
        install(prepared.binding, prepared.buffers, attachment)
    }

    /// Validate the complete set of physical changes, and apply it unless
    /// `testing`. No commit spans two devices, and a device's test sees the
    /// whole device, so each device tests its part before any applies one,
    /// and then each applies its part with one modeset.
    ///
    /// A device that fails after another applied its part leaves that one's
    /// new outputs stale, so a reconcile gives them bindings anew.
    package func configure(
        _ changes: OutputDeviceChanges, testing: Bool
    ) async -> RendererRetirementResult {
        if let refusal = refusal(of: changes, testing: testing) { return refusal }
        // Turning on a display of a closed device opens the device. One
        // opened only for a test, or for a change that does not apply,
        // closes again.
        var opened = false
        var result = RendererRetirementResult.complete
        for (device, part) in parts(of: changes)
        where !part.replace.isEmpty && displays[device] == nil {
            do {
                try await show(device, for: changes.generation)
                opened = true
            } catch {
                rendererDrmLog.error("output change: a display device cannot open: \(error)")
                result = .failed
                break
            }
        }
        if result == .complete { result = await apply(changes, testing: testing) }
        if opened, testing || result != .complete { await closeEmptyDisplays() }
        return result
    }

    /// Validate `changes`, which the displays they concern can take, and
    /// apply them unless `testing`.
    private func apply(
        _ changes: OutputDeviceChanges, testing: Bool
    ) async -> RendererRetirementResult {
        defer { discardPrepared() }
        if !changes.retiring.isEmpty {
            var modesets: [(device: Int, part: OutputDeviceChanges, outputs: [PreparedOutput])] =
                []
            for (device, part) in parts(of: changes) where !part.retiring.isEmpty {
                let selectedBefore = Set(
                    modesets.flatMap { $0.outputs.map(\.binding.generation) })
                switch await select(part, on: device, keeping: selectedBefore, testing: testing) {
                case .failure(let refusal): return refusal.result
                case .success(let outputs): modesets.append((device, part, outputs))
                }
            }
            if testing { return .complete }
            var applied: [PreparedOutput] = []
            for modeset in modesets {
                let result = await apply(modeset.part, modeset.outputs, on: modeset.device)
                guard result == .complete else {
                    for output in applied { outputs[output.binding.outputID]?.isStale = true }
                    return result
                }
                applied += modeset.outputs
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

    /// `changes` as each device takes them, by the device.
    private func parts(of changes: OutputDeviceChanges) -> [(Int, OutputDeviceChanges)] {
        var parts: [Int: OutputDeviceChanges] = [:]
        let empty = OutputDeviceChanges(generation: changes.generation)
        for outputID in changes.disable {
            parts[DeviceConnector(outputID: outputID).device, default: empty].disable.insert(
                outputID)
        }
        for update in changes.replace {
            parts[DeviceConnector(outputID: update.output.id).device, default: empty].replace
                .append(update)
        }
        for update in changes.adjust {
            parts[DeviceConnector(outputID: update.output.id).device, default: empty].adjust
                .append(update)
        }
        return parts.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// Show `selected` and disable what `part` disables on `device`, with one
    /// modeset.
    private func apply(
        _ part: OutputDeviceChanges, _ selected: [PreparedOutput], on device: Int
    ) async -> RendererRetirementResult {
        // Only the real modeset initializes the selected buffers.
        var modeset = DeviceModeset(disabled: part.disable)
        for output in selected {
            let buffers = output.buffers
            let owner = renderer(of: output.binding.outputID)
            guard let drawn = await owner.run({ $0.drawBlack(into: buffers) }) ?? nil
            else { return .failed }
            modeset.shown.append(output.shown(drawn: drawn))
        }
        if let refusal = refusal(of: part, testing: false) { return refusal }
        guard let display = displays[device]?.display else { return .failed }
        let applied = await display.run { [modeset] in $0.apply(modeset) } ?? .failed
        guard applied == .complete else { return applied }
        for outputID in part.retiring { forget(outputID) }
        // A pause that began meanwhile retires the new bindings.
        guard isCurrent(part) else { return .failed }
        for output in selected {
            install(output.binding, output.buffers, output.attachment)
        }
        return .complete
    }

    /// Whether `changes` were made for the outputs as they are.
    private func isCurrent(_ changes: OutputDeviceChanges) -> Bool {
        state.admitsPresentation
            && presentDisplays.allSatisfy {
                $0.display.pendingTopology?.result.snapshot.generation == changes.generation
            }
            && changes.adjust.allSatisfy { outputs[$0.output.id]?.isStale == false }
    }

    /// What `changes` come to without touching a device, where they cannot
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

    /// Replacements for the outputs `changes` replaces on `device`, in
    /// layouts the device takes all together. They stay prepared, as do the
    /// bindings `selected` before them on other devices.
    private func select(
        _ changes: OutputDeviceChanges, on device: Int, keeping selected: Set<UInt64>,
        testing: Bool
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
        let kept = selected.union(preferred.map(\.binding.generation))
        for layouts in DeviceLayoutSearch(modifiers: modifiers, overlays: []) {
            let outputs = await replacements(changes.replace, in: layouts, or: preferred)
            if let refusal = refusal(of: changes, testing: testing) {
                return .failure(ChangeRefusal(result: refusal))
            }
            if let outputs {
                let modeset = DeviceModeset(
                    disabled: changes.disable, shown: outputs.map { $0.shown() })
                if let display = displays[device]?.display,
                    await display.run({ $0.takes(modeset) }) == true
                {
                    return .success(outputs)
                }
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

    /// Retire a topology change set without waiting for a flip: on each
    /// device all of its part or none, and every stale binding with it. A
    /// draining set is retried once the displays' flips drained. A device
    /// that is gone is not asked: its outputs are let go of at once.
    package func retireOutputs(_ outputIDs: Set<UInt64>) async -> RendererRetirementResult {
        var result = RendererRetirementResult.complete
        for (device, presented) in displays.sorted(by: { $0.key < $1.key }) {
            let own = outputIDs.filter { DeviceConnector(outputID: $0).device == device }
            let retired =
                presented.isGone
                ? .complete : await presented.display.run { $0.retire(own) } ?? .complete
            if retired == .complete {
                for (outputID, output) in outputs
                where DeviceConnector(outputID: outputID).device == device
                    && (output.isStale || own.contains(outputID))
                {
                    forget(outputID)
                }
            } else if result != .failed {
                result = retired
            }
        }
        return result
    }
}
