import Glibc
import NucleusCompositorDrmC
internal import NucleusRenderModel
package import NucleusRenderer
internal import NucleusRendererVulkan
internal import Vulkan
internal import VulkanC

@MainActor
extension DRMScanoutPresenter {
    /// Attach one globally allocated KMS pipeline. A replacement is retired before
    /// its new scanout owners become visible, so no framebuffer is destroyed while
    /// the kernel can still reference it.
    package func attachOutput(
        outputId: UInt64,
        logicalX: Double, logicalY: Double,
        logicalWidth: Double, logicalHeight: Double,
        pixelWidth: UInt32, pixelHeight: UInt32,
        fractionalScale: Double,
        connectorId: UInt32, crtcId: UInt32,
        planeId: UInt32, cursorPlaneId: UInt32,
        modeBlobId: UInt32, vrrCapable: Bool,
        adaptiveSync: Bool? = nil,
        color: OutputColorState,
        ringDepth: Int = 2
    ) throws(OutputAttachFailure) {
        let generation = nextBindingGeneration
        nextBindingGeneration &+= 1
        guard
            let drm = DrmOutput.discover(
                device: drmDevice,
                connectorId: connectorId,
                crtcId: crtcId,
                planeId: planeId,
                cursorPlaneId: cursorPlaneId,
                modeBlobId: modeBlobId,
                width: pixelWidth,
                height: pixelHeight,
                vrrCapable: vrrCapable,
                adaptiveSync: adaptiveSync,
                hdr: color.hdr,
                onPageFlip: { [weak self] event in
                    self?.notePageFlipComplete(
                        outputId, generation, event)
                }
            )
        else {
            if modeBlobId != 0 {
                _ = drmModeDestroyPropertyBlob(
                    drmDeviceFd, modeBlobId)
            }
            throw .missingAtomicProperties
        }
        guard drm.supportsInFence else { throw .missingRenderFence }
        if color.hdr != nil, drm.hdrMetadataBlobId == 0 {
            throw .hdrUnavailable(
                drm.props.connHdrOutputMetadata == 0 || drm.props.colorspaceBT2020 == nil
                    ? "the connector has no HDR_OUTPUT_METADATA or BT2020_RGB Colorspace"
                    : "the kernel refused the HDR metadata")
        }

        // The slots allocate in layouts the primary plane scans out and the
        // renderer draws into, never in the driver's implicit choice.
        let planeFormats = collectPlaneFormats(fd: drmDeviceFd, planeId: planeId)
        let scanoutFormat: ScanoutFormat
        do {
            scanoutFormat = try selectScanoutFormat(
                plane: planeFormats,
                renderTarget: FormatSet(
                    core.gpu.renderTargetDmaBufFormats.map { ($0.format, $0.modifier) }),
                copyDestination: scanoutAllocation.crossesDevices
                    ? FormatSet(
                        core.gpu.copyDestinationDmaBufFormats.map { ($0.format, $0.modifier) })
                    : nil,
                linkBitsPerComponent: drm.props.linkBitsPerComponent,
                hdr: color.hdr != nil)
        } catch {
            rendererDrmLog.error("connector \(connectorId): \(error)")
            if color.hdr != nil {
                throw .hdrUnavailable("no ten-bit layout is both scanned out and rendered to")
            }
            throw .noScanoutFormat
        }

        var slots: [ScanoutSlot] = []
        slots.reserveCapacity(ringDepth)
        for slotIndex in 0..<ringDepth {
            guard
                let slot = makeScanoutSlot(
                    width: pixelWidth,
                    height: pixelHeight,
                    format: scanoutFormat)
            else {
                rendererDrmLog.error(
                    "connector \(connectorId): scanout slot \(slotIndex) allocation failed")
                throw .scanoutAllocationFailed
            }
            slots.append(slot)
        }

        if bindings[outputId] != nil {
            guard retireOutputs(Set([outputId])) == .complete else {
                throw .priorFlipPending
            }
        }
        scanoutSurfaces.removeOutput(outputId)
        let cursorPlane = DrmCursorPlane.create(
            gbm: gbm,
            planeId: cursorPlaneId,
            planeFormats: collectPlaneFormats(fd: drmDeviceFd, planeId: cursorPlaneId),
            crtcId: crtcId,
            props: drm.cursorProps,
            width: cursorPlaneSize.width,
            height: cursorPlaneSize.height)
        if let cursorPlane, !cursorPixels.isEmpty {
            cursorPlane.upload(
                pixels: cursorPixels,
                srcWidth: Int(cursorImageWidth),
                srcHeight: Int(cursorImageHeight))
        }
        bindings[outputId] = RenderOutputBinding(
            outputId: outputId,
            generation: generation,
            drm: drm,
            slots: slots,
            format: vulkanFormatForDrm(scanoutFormat.format),
            queueFamily: core.gpu.device.graphicsQueueFamily,
            width: Int32(pixelWidth),
            height: Int32(pixelHeight),
            logicalRect: OutputRect(
                x: logicalX, y: logicalY,
                width: logicalWidth, height: logicalHeight),
            fractionalScale: fractionalScale,
            cursorPlane: cursorPlane)
        if !scanoutAllocation.crossesDevices { primaryPlaneFormats[outputId] = planeFormats }
        staleBindings.remove(outputId)
        core.attachOutputGeometry(
            outputID: outputId,
            logicalX: logicalX,
            logicalY: logicalY,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            fractionalScale: fractionalScale)
        core.setOutputColor(
            outputID: outputId, color: color,
            targetBits: drmBitsPerComponent(scanoutFormat.format))
        rendererDrmLog.info(
            "connector \(connectorId): attached \(pixelWidth)x\(pixelHeight) crtc=\(crtcId) "
                + "primary_plane=\(planeId) explicit_render_fence=\(drm.supportsInFence) "
                + "scanout=\(drmFourccName(scanoutFormat.format)) "
                + "link_bpc=\(drm.props.linkBitsPerComponent) "
                + (color.hdr != nil
                    ? "hdr10 sdr_white=\(Int(color.luminance.referenceWhite)) " : "")
                + "preserves_srgb=\(core.outputScanoutSpace(outputId)?.isSRGB == true) "
                + "color_pipelines=\(drm.colorPipelines?.pipelines.map(\.name) ?? []) "
                + "modifiers=\(slots.map { "0x" + String($0.modifier, radix: 16) })"
                + (scanoutFormat.copySourceModifiers.isEmpty
                    ? "" : " copied_from=0x\(String(slots[0].buffer.modifier, radix: 16))")
                + passedOver(
                    scanoutFormat.format, plane: planeFormats,
                    linkBitsPerComponent: drm.props.linkBitsPerComponent,
                    hdr: color.hdr != nil, crossesDevices: scanoutAllocation.crossesDevices))
    }

    /// The preferred formats the output passed over for `chosen`, and which
    /// side lacked each: the plane, the renderer's render targets, or its
    /// linear copies.
    private func passedOver(
        _ chosen: UInt32, plane: FormatSet, linkBitsPerComponent: Int, hdr: Bool,
        crossesDevices: Bool
    ) -> String {
        let preferred = scanoutFormatPreference(
            linkBitsPerComponent: linkBitsPerComponent, hdr: hdr)
        let skipped = preferred.prefix { $0 != chosen }.map { format -> String in
            var lacking: [String] = []
            if plane.get(format) == nil { lacking.append("plane") }
            if !core.gpu.renderTargetDmaBufFormats.contains(where: { $0.format == format }) {
                lacking.append("render")
            }
            if crossesDevices,
                !core.gpu.copyDestinationDmaBufFormats.contains(where: {
                    $0.format == format && $0.modifier == drmFormatModLinear
                })
            {
                lacking.append("linear-copy")
            }
            return "\(drmFourccName(format)):\(lacking.joined(separator: "+"))"
        }
        return skipped.isEmpty ? "" : " passed_over=\(skipped.joined(separator: ","))"
    }

    private func makeScanoutSlot(
        width: UInt32,
        height: UInt32,
        format: ScanoutFormat
    ) -> ScanoutSlot? {
        switch scanoutAllocation {
        case .native:
            guard
                let buffer = ScanoutBuffer.allocate(
                    gbm: gbm, drmFormat: format.format, width: width, height: height,
                    modifiers: format.modifiers, usage: .scanout, device: core.gpu.device)
            else {
                rendererDrmLog.error("GBM scanout buffer/Vulkan DMA-BUF import failed")
                return nil
            }
            guard let framebuffer = buffer.makeFramebuffer(device: drmDevice) else {
                rendererDrmLog.error(
                    "drmModeAddFB2WithModifiers failed errno=\(rendererErrno()) "
                        + "modifier=\(buffer.modifier)")
                return nil
            }
            return ScanoutSlot(buffer: buffer, framebuffer: framebuffer)
        case .prime(let render):
            // The GPU renders in its own memory and layout, then copies the
            // frame into linear system memory the display device reads.
            guard
                let buffer = ScanoutBuffer.allocate(
                    gbm: render, drmFormat: format.format, width: width, height: height,
                    modifiers: format.copySourceModifiers, usage: .renderableOnly,
                    device: core.gpu.device),
                let destination = ExportedDmaBufImage.allocate(
                    device: core.gpu.device, width: width, height: height,
                    drmFormat: format.format, modifiers: format.modifiers,
                    use: .copyDestination, memory: .hostCached),
                let copy = DmaBufImageCopy(device: core.gpu.device)
            else {
                rendererDrmLog.error(
                    "the frame's image or the buffer it is copied into could not be made")
                return nil
            }
            guard let framebuffer = destination.makeFramebuffer(importingInto: gemHandleTable)
            else {
                rendererDrmLog.error(
                    "importing the copied frame's buffer into the display failed "
                        + "errno=\(rendererErrno())")
                return nil
            }
            return ScanoutSlot(
                buffer: buffer, framebuffer: framebuffer,
                crossDevice: (destination, copy))
        }
    }

    /// Discover and globally allocate the connected outputs without mutating live
    /// KMS bindings. The composition root applies this immutable proposal.
    package func proposeConnectedOutputTopology()
        -> OutputTopologyProposal?
    {
        switch backendState {
        case .active, .resuming:
            break
        case .pausing, .inactive, .failed:
            return nil
        }
        guard
            DrmCapabilities.enableAtomicModesetting(
                fd: drmDeviceFd)
        else {
            rendererDrmLog.error(
                "failed to enable universal planes/atomic modesetting errno=\(rendererErrno())")
            return nil
        }
        let generation = nextTopologyGeneration
        nextTopologyGeneration &+= 1
        if nextTopologyGeneration == 0 {
            nextTopologyGeneration = 1
        }
        guard
            let inventory = DrmTopologyDiscovery.scan(
                fd: drmDeviceFd, generation: generation)
        else {
            rendererDrmLog.error(
                "whole-device topology discovery failed errno=\(rendererErrno())")
            return nil
        }
        let plan = DrmTopologyPlanner.plan(
            inventory, preserving: appliedTopologySnapshot)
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

    package func applyProposedOutput(
        _ proposed: ConnectedOutput,
        mode choice: OutputModeChoice,
        logicalX: Double,
        logicalY: Double,
        logicalWidth: Double,
        logicalHeight: Double,
        fractionalScale: Double,
        adaptiveSync: Bool? = nil,
        color: OutputColorState
    ) throws(OutputAttachFailure) {
        switch backendState {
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
        switch choice {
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
        guard let modeBlobID = mode.createModeBlob(fd: drmDeviceFd) else {
            throw .modeRejected
        }
        try attachOutput(
            outputId: proposed.id,
            logicalX: logicalX,
            logicalY: logicalY,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            pixelWidth: UInt32(mode.hdisplay),
            pixelHeight: UInt32(mode.vdisplay),
            fractionalScale: fractionalScale,
            connectorId: assignment.connectorID.rawValue,
            crtcId: assignment.crtcID.rawValue,
            planeId: assignment.primaryPlaneID.rawValue,
            cursorPlaneId:
                assignment.cursorPlaneID?.rawValue ?? 0,
            modeBlobId: modeBlobID,
            vrrCapable: connector.vrrCapable,
            adaptiveSync: adaptiveSync, color: color)
    }

    /// Move or rescale an attached output, or change its variable-refresh
    /// preference, without a modeset: the scanout binding and its mode are
    /// kept, and the next frame composes the new placement in full.
    /// Returns false when the output is not attached.
    package func reconfigureOutput(
        _ outputID: UInt64,
        logicalX: Double,
        logicalY: Double,
        logicalWidth: Double,
        logicalHeight: Double,
        fractionalScale: Double,
        adaptiveSync: Bool?,
        color: OutputColorState
    ) -> Bool {
        guard let binding = bindings[outputID], !staleBindings.contains(outputID) else {
            return false
        }
        core.setOutputColor(
            outputID: outputID, color: color, targetBits: binding.scanoutBitsPerComponent)
        binding.logicalRect = OutputRect(
            x: logicalX, y: logicalY, width: logicalWidth, height: logicalHeight)
        binding.fractionalScale = fractionalScale
        binding.drm.vrr.setAdaptiveSync(adaptiveSync)
        core.updateOutputGeometry(
            outputID: outputID,
            logicalX: logicalX,
            logicalY: logicalY,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            fractionalScale: fractionalScale)
        return true
    }

    /// Whether an output is currently set to drive variable refresh.
    ///
    /// Reports the policy in force rather than the last committed frame's
    /// decision: VRR is engaged per frame on direct-scanout eligibility, so the
    /// per-frame value would flicker in a display tool for reasons that have
    /// nothing to do with configuration.
    package func adaptiveSyncEnabled(outputID: UInt64) -> Bool {
        guard let binding = bindings[outputID] else { return false }
        return binding.drm.vrr.capable && binding.drm.vrr.policy != .disabled
    }

    @discardableResult
    package func retireOutput(
        _ outputID: UInt64
    ) -> RendererRetirementResult {
        retireOutputs(Set([outputID]))
    }

    /// Retire a topology change set with one device-wide atomic disable. This
    /// method never waits: accepted page flips and kernel-busy disables remain
    /// owned by the normal DRM reactor path, and callers retry without allowing
    /// another present into the retiring topology generation.
    @discardableResult
    package func retireOutputs(
        _ outputIDs: Set<UInt64>
    ) -> RendererRetirementResult {
        let retiring = outputIDs.sorted().compactMap {
            bindings[$0]
        }
        guard !retiring.isEmpty else { return .complete }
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
                    fd: drmDeviceFd,
                    flags: drmModeAtomicAllowModeset)
            else {
                let code = rendererErrno()
                commitErrno = code == 0 ? EINVAL : code
                diagnosticLines = builder.diagnosticLines()
                return .rejected(errno: commitErrno)
            }
            let rc = unsafe builder.commit(
                fd: drmDeviceFd,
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
                "outputs \(retiring.map(\.outputId)): retirement draining"
                    + (commitErrno == EBUSY
                        ? " after kernel EBUSY"
                        : " pending page flip"))
            return .draining
        case .failed:
            rendererDrmLog.error(
                "outputs \(retiring.map(\.outputId)): atomic retirement failed errno=\(commitErrno)"
            )
            for line in diagnosticLines { rendererDrmLog.error(line) }
            return .failed
        case .complete:
            break
        }
        for binding in retiring {
            retiredFlipTokens.append(binding.drm.flipToken)
            removeRetiredBinding(binding)
        }
        return .complete
    }

    private func removeRetiredBinding(
        _ binding: RenderOutputBinding
    ) {
        let outputID = binding.outputId
        bindings[outputID] = nil
        staleBindings.remove(outputID)
        primaryPlaneFormats[outputID] = nil
        scanoutCandidates[outputID] = nil
        lastScanoutDecision[outputID] = nil
        planeColorSolutions[outputID] = nil
        compositionPlaneColors[outputID] = nil
        planeConvertedCompositions.remove(outputID)
        cursorPresentDirty.remove(outputID)
        forcedPresentOutputIDs.remove(outputID)
        writebackRequests.removeValue(forKey: outputID)?.abandon()
        writebacksAwaitingFlip.removeValue(forKey: outputID)?.abandon()
        writebacksBeingWritten.removeValue(forKey: outputID)?.abandon()
        scanoutSurfaces.removeOutput(outputID)
        core.detachOutputGeometry(outputID: outputID)
    }

    package func commitProposedTopology(
        generation: UInt64,
        appliedOutputIDs: Set<UInt64>
    ) {
        guard let pendingTopology,
            pendingTopology.result.snapshot.generation == generation
        else { return }
        appliedTopologySnapshot = OutputTopologySnapshot(
            generation: generation,
            assignments:
                pendingTopology.result.snapshot.assignments.filter {
                    appliedOutputIDs.contains(
                        UInt64($0.connectorID.rawValue))
                })
        if let appliedTopologySnapshot {
            backendState = .active(appliedTopologySnapshot)
        }
        self.pendingTopology = nil
        rendererDrmLog.info(
            "applied outputs=\(appliedOutputIDs.count)")
    }
}
