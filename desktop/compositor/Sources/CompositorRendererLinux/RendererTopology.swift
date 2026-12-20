import CompositorDrmC
import Glibc
internal import Renderer

extension DRMDisplayDevice {
    /// Discover and globally allocate the connected outputs without mutating live
    /// KMS bindings. The composition root applies this immutable proposal.
    package func proposeTopology() -> OutputTopologyProposal? {
        switch state {
        case .active, .resuming:
            break
        case .pausing, .inactive, .failed:
            return nil
        }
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
                    driven: bindings[outputID] != nil
                        && !staleBindings.contains(outputID)))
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

    /// A new binding of `proposed`, an output of the pending proposal, driven
    /// as `attachment` says.
    fileprivate func makeBinding(
        _ proposed: ConnectedOutput, _ attachment: OutputAttachment
    ) throws(OutputAttachFailure) -> DisplayBinding {
        switch state {
        case .active, .resuming:
            break
        case .pausing, .inactive, .failed:
            throw .backendInactive
        }
        guard let pendingTopology,
            pendingTopology.result.snapshot.generation
                == proposed.topologyGeneration,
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
        return try makeBinding(
            outputID: proposed.id, assignment: assignment, mode: mode,
            vrrCapable: connector.vrrCapable, attachment: attachment)
    }

    package func commitTopology(generation: UInt64, appliedOutputIDs: Set<UInt64>) {
        guard let pendingTopology,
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
        state = .active(applied)
        self.pendingTopology = nil
        rendererDrmLog.info(
            "applied outputs=\(appliedOutputIDs.count)")
    }

    /// Disable `retiring` with one device-wide atomic commit. This
    /// method never waits: accepted page flips and kernel-busy disables remain
    /// owned by the normal DRM reactor path, and callers retry without allowing
    /// another present into the retiring topology generation.
    fileprivate func disable(_ retiring: [DisplayBinding]) -> RendererRetirementResult {
        var commitErrno: Int32 = 0
        var diagnosticLines: [String] = []
        let result = retireDrmOutputs(retiring.map(\.drm)) { disabling in
            guard var builder = AtomicRequestBuilder() else {
                commitErrno = ENOMEM
                return .rejected(errno: commitErrno)
            }
            for output in disabling {
                guard output.addAtomicState(.disabled, into: &builder) else {
                    commitErrno = EINVAL
                    return .rejected(errno: commitErrno)
                }
            }
            guard
                builder.validates(
                    fd: fd,
                    flags: drmModeAtomicAllowModeset)
            else {
                let code = rendererErrno()
                commitErrno = code == 0 ? EINVAL : code
                diagnosticLines = builder.diagnosticLines()
                return .rejected(errno: commitErrno)
            }
            let rc = unsafe builder.commit(
                fd: fd,
                flags: drmModeAtomicAllowModeset)
            diagnosticLines = builder.diagnosticLines()
            guard rc == 0 else {
                let code = rendererErrno()
                commitErrno = code == 0 ? EINVAL : code
                return .rejected(errno: commitErrno)
            }
            return .accepted
        }
        switch result {
        case .draining:
            rendererDrmLog.debug(
                "outputs \(retiring.map(\.outputID)): retirement draining"
                    + (commitErrno == EBUSY
                        ? " after kernel EBUSY"
                        : " pending page flip"))
        case .failed:
            rendererDrmLog.error(
                "outputs \(retiring.map(\.outputID)): atomic retirement failed errno=\(commitErrno)"
            )
            for line in diagnosticLines { rendererDrmLog.error(line) }
        case .complete:
            break
        }
        return result
    }
}

@MainActor
extension DRMScanoutPresenter {
    /// A replacement ready to apply: the pipeline and the buffers it scans
    /// out. Until `install`, the applied binding, its scanout owners and the
    /// renderer's geometry are untouched.
    private struct PreparedOutput {
        let binding: DisplayBinding
        let buffers: ScanoutRenderer.PreparedSwapchain
        let attachment: OutputAttachment

        var swapchain: ScanoutSwapchain { buffers.swapchain }
    }

    private func prepare(
        _ proposed: ConnectedOutput, _ attachment: OutputAttachment, modifier: UInt64? = nil
    ) throws(OutputAttachFailure) -> PreparedOutput {
        let binding = try display.makeBinding(proposed, attachment)
        let buffers = try frames.prepareSwapchain(
            outputID: binding.outputID, generation: binding.generation,
            planes: display.planeFacts(of: binding),
            size: (binding.drm.width, binding.drm.height), hdr: attachment.color.hdr != nil,
            modifier: modifier)
        return PreparedOutput(binding: binding, buffers: buffers, attachment: attachment)
    }

    private func install(_ prepared: PreparedOutput) {
        let binding = prepared.binding
        let drm = binding.drm
        let color = prepared.attachment.color
        display.install(binding)
        frames.attach(prepared.swapchain, prepared.attachment)
        let preservesSRGB =
            renderer.core.outputScanoutSpace(binding.outputID)?.isSRGB == true
        rendererDrmLog.info(
            "connector \(drm.connectorId): attached \(drm.width)x\(drm.height) "
                + "crtc=\(drm.crtcId) "
                + "primary_plane=\(drm.planeId) explicit_render_fence=\(drm.supportsInFence) "
                + "link_bpc=\(drm.props.linkBitsPerComponent) "
                + (color.hdr != nil
                    ? "hdr10 sdr_white=\(Int(color.luminance.referenceWhite)) " : "")
                + "preserves_srgb=\(preservesSRGB) "
                + "color_pipelines=\(drm.colorPipelines?.pipelines.map(\.name) ?? []) "
                + prepared.buffers.description)
    }

    /// Attach one output of the current proposal, whose first frame is its
    /// modeset.
    package func attach(
        _ proposed: ConnectedOutput, _ attachment: OutputAttachment
    ) throws(OutputAttachFailure) {
        let prepared = try prepare(proposed, attachment)
        guard display.bindings[proposed.id] == nil else { throw .priorFlipPending }
        install(prepared)
    }

    /// Validate the complete set of physical changes on this device. An
    /// active CRTC outside the request keeps its kernel state, so the
    /// driver's shared-resource check includes its bandwidth as well.
    package func configure(_ changes: OutputDeviceChanges, testing: Bool)
        -> RendererRetirementResult
    {
        func authorized() -> Bool {
            display.state.admitsPresentation
                && display.pendingTopology?.result.snapshot.generation == changes.generation
                && changes.adjust.allSatisfy {
                    display.bindings[$0.output.id] != nil
                        && !display.staleBindings.contains($0.output.id)
                }
        }
        guard authorized() else { return .failed }
        let retiring = changes.retiring.sorted().compactMap { display.bindings[$0] }
        if !testing && retiring.contains(where: { $0.drm.pageFlipPending }) { return .draining }
        if !retiring.isEmpty || !changes.replace.isEmpty {
            var defaults: [UInt64: PreparedOutput] = [:]
            var modifiers: [UInt64: [UInt64]] = [:]
            for update in changes.replace {
                let id = update.output.id
                do {
                    let prepared = try prepare(update.output, update.attachment)
                    defaults[id] = prepared
                    let preferred = prepared.swapchain.slots.reserve()?.buffer.modifier
                    modifiers[id] = prepared.buffers.layouts.filter { $0 != preferred }
                } catch {
                    rendererDrmLog.error("output \(id): preparation failed: \(error)")
                    return .failed
                }
            }
            var selected: [(PreparedOutput, OutputBufferPool<ScanoutSlot>.Reservation)] = []
            let disabling = retiring.filter { changes.disable.contains($0.outputID) }
            func addDisables(to builder: inout AtomicRequestBuilder) -> Bool {
                for binding in disabling {
                    guard binding.drm.addAtomicState(.disabled, into: &builder) else {
                        return false
                    }
                }
                return true
            }
            let valid = DeviceLayoutSearch.validate(modifiers: modifiers, overlays: []) { layouts in
                guard var probe = AtomicRequestBuilder(), addDisables(to: &probe) else {
                    return false
                }
                selected.removeAll()
                for update in changes.replace {
                    let id = update.output.id
                    var candidate = defaults[id]
                    if case .explicit(let modifier) = layouts[id] {
                        rendererDrmLog.info(
                            "output \(id): shared state rejected, testing modifier \(modifier)")
                        candidate = try? prepare(
                            update.output, update.attachment, modifier: modifier)
                    }
                    guard let candidate, let slot = candidate.swapchain.slots.reserve(),
                        candidate.binding.drm.addAtomicState(
                            .active(
                                .init(
                                    framebufferID: slot.buffer.fbId, vrrEnabled: false, cursor: nil)
                            ), into: &probe)
                    else { return false }
                    selected.append((candidate, slot))
                }
                return probe.validates(fd: display.fd, flags: drmModeAtomicAllowModeset)
            }
            guard valid else { return .failed }
            if testing { return .complete }
            guard authorized(), var builder = AtomicRequestBuilder(), addDisables(to: &builder)
            else { return .failed }
            // Only the real modeset initializes the selected buffers. Hold
            // every reservation through the blocking ioctl and separately
            // through GPU and PRIME completion, even on kernel rejection.
            var blanks: [CompositeFrame] = []
            for (prepared, slot) in selected {
                guard let blank = frames.drawBlack(slot, of: prepared.swapchain),
                    prepared.binding.drm.addAtomicState(
                        .active(
                            .init(
                                framebufferID: slot.buffer.fbId,
                                inFenceFD: blank.sync.syncFd, vrrEnabled: false, cursor: nil)),
                        into: &builder)
                else { return .failed }
                blanks.append(blank)
            }
            // Blocking commit. No userspace event token crosses this ioctl.
            guard authorized(),
                unsafe builder.commit(fd: display.fd, flags: drmModeAtomicAllowModeset) == 0
            else { return .failed }
            for blank in blanks { blank.sync.closeSyncFd() }
            for binding in retiring {
                precondition(binding.drm.beginRetirement())
                binding.drm.noteScanoutDisabled()
                remove(binding)
            }
            for (prepared, slot) in selected {
                prepared.binding.drm.noteBlockingModeset(retaining: slot)
                install(prepared)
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

    /// Move or rescale an attached output, or change its variable-refresh
    /// preference, without a modeset: the scanout binding and its mode are
    /// kept, and the next frame composes the new placement in full.
    /// Returns false when the output is not attached.
    package func reconfigure(_ outputID: UInt64, _ attachment: OutputAttachment) -> Bool {
        guard let binding = display.bindings[outputID], !display.staleBindings.contains(outputID)
        else { return false }
        binding.drm.vrr.setAdaptiveSync(attachment.adaptiveSync)
        frames.reconfigure(outputID, attachment)
        return true
    }

    /// Retire a topology change set, all or none, without waiting. A draining
    /// set is retried once the display's flips drained.
    package func retireOutputs(_ outputIDs: Set<UInt64>) -> RendererRetirementResult {
        let retiring = outputIDs.sorted().compactMap { display.bindings[$0] }
        guard !retiring.isEmpty else { return .complete }
        let result = display.disable(retiring)
        if result == .complete { for binding in retiring { remove(binding) } }
        return result
    }

    private func remove(_ binding: DisplayBinding) {
        display.remove(binding)
        frames.detach(binding.outputID)
    }
}
