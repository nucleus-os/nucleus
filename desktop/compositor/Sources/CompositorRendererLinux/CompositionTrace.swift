internal import Renderer
import Tracy

/// What a composed frame waited for, and how long the GPU drew it, known once
/// it flipped.
struct CompositionCost: Equatable {
    /// How many client buffers the frame waited on.
    var clientAcquireCount: Int
    /// When the last of them signaled, where its fence tells.
    var latestClientAcquireNs: UInt64?
    /// How long the GPU drew the frame, where it measures that.
    var gpuElapsedNs: UInt64?
    /// Passes in submission order when pass timing was requested and available.
    var passes: [RenderPassTime] = []
}

/// A composed frame's telemetry as reports and trace plots, which
/// `tools/frame-inspector.sql` reads by name.
extension RenderFrameTelemetry {
    /// Plot how the frame was drawn, inside the zone of its request.
    func traceDrawing(request: UInt64, uploads: RenderCoreClientUploadStats) {
        Trace.report(
            track: "Composition", "renderer.composition",
            flow: .begin(vulkanContextID, frameSerial),
            ("context", vulkanContextID), ("serial", frameSerial),
            ("output", outputID), ("request", request),
            ("operations", operationCount), ("drawn_operations", drawnOperationCount),
            ("clear_pixels", clearPixels), ("draw_pixels", drawPixels),
            ("skipped_draw_pixels", skippedDrawPixels), ("passes", passCount),
            ("intermediate_bytes", intermediateBytes))
        if let attachments {
            Trace.report(
                track: "Composition", "renderer.attachments",
                ("context", vulkanContextID), ("serial", frameSerial),
                ("composition", attachments.composition), ("target", attachments.target),
                ("pointer_blend", attachments.pointerBlend), ("retained", attachments.retained))
        }
        if groupReadPixels > 0 {
            Trace.report(
                track: "Composition", "renderer.retained",
                ("context", vulkanContextID), ("serial", frameSerial),
                ("read_pixels", groupReadPixels), ("write_pixels", groupWritePixels),
                ("bytes", groupBytes))
        }
        Trace.plot("swift.renderer.frame.acquire_target_ns", acquireTargetNs)
        Trace.plot("swift.renderer.frame.target_wrap_ns", targetWrapNs)
        Trace.plot("swift.renderer.frame.tree_snapshot_ns", treeSnapshotNs)
        Trace.plot("swift.renderer.frame.plan_ns", timings.planNs)
        Trace.plot("swift.renderer.frame.resolve_ns", timings.resolveNs)
        Trace.plot("swift.renderer.frame.accumulator_ns", timings.accumulatorNs)
        Trace.plot("swift.renderer.frame.damage_ns", timings.damageNs)
        Trace.plot("swift.renderer.frame.composite_ns", timings.compositeNs)
        Trace.plot("swift.renderer.frame.blit_ns", timings.blitNs)
        Trace.plot("swift.renderer.frame.frame_snap_ns", timings.frameSnapNs)
        Trace.plot("swift.renderer.frame.submit_ns", timings.submitNs)
        Trace.plot("swift.renderer.frame.driver_total_ns", timings.totalNs)
        Trace.plot(
            "swift.renderer.frame.driver_residual_ns",
            residual(
                of: timings.totalNs,
                phases: [
                    timings.planNs, timings.resolveNs, timings.accumulatorNs, timings.damageNs,
                    timings.compositeNs, timings.blitNs, timings.frameSnapNs, timings.submitNs,
                ]))
        Trace.plot("swift.renderer.frame.resource_summary_ns", timings.resourceSummaryNs)
        Trace.plot("swift.renderer.frame.record_total_ns", recordNs)
        Trace.plot(
            "swift.renderer.frame.record_residual_ns",
            residual(of: recordNs, phases: [targetWrapNs, treeSnapshotNs, timings.totalNs]))
        Trace.plot("swift.renderer.frame.fence_export_ns", backendFinalizeNs)
        Trace.plot("swift.renderer.frame.record_to_offer_ns", recordToOfferNs)
        Trace.plot("swift.renderer.frame.referenced_surfaces", referencedSurfaceCount)
        Trace.plot("swift.renderer.frame.unique_textures", uniqueTextureCount)
        Trace.plot("swift.renderer.frame.paint_requests", paintRequestCount)
        Trace.plot("swift.renderer.frame.shadow_materials", shadowMaterialCount)
        Trace.plot("swift.renderer.frame.backdrop_blur_regions", backdropBlurRegionCount)
        Trace.plot("swift.renderer.frame.changed_surfaces", changedSurfaceCount)
        Trace.plot("swift.renderer.frame.damage_rects", damageRectCount)
        Trace.plot("swift.renderer.frame.damage_pixels", damagePixelCount)
        Trace.plot("swift.renderer.frame.full_damage", UInt64(fullDamage ? 1 : 0))
        for duration in clientCommitToRenderNs {
            Trace.plot("swift.renderer.client_commit_to_render_ns", duration)
        }
        Trace.plot("swift.renderer.client_upload.enqueued", uploads.enqueued)
        Trace.plot("swift.renderer.client_upload.coalesced", uploads.coalesced)
        Trace.plot("swift.renderer.client_upload.uploaded", uploads.uploaded)
        Trace.plot("swift.renderer.client_upload.failed", uploads.failed)
        Trace.plot("swift.renderer.client_upload.pending_bytes", uploads.pendingBytes)
        Trace.plot("swift.renderer.client_upload.staged_bytes", uploads.stagedBytes)
    }

    /// Graphite finishes independently of image timing. A receipt identifies
    /// the submission, even when only a later observation can date the image.
    func traceCompletion(_ flip: ScanoutFlip, offeredNs: UInt64, cost: CompositionCost) {
        guard Trace.enabled else { return }
        let zone = Trace.beginZone("renderer.completion")
        defer { zone.end() }
        Trace.report(
            track: "Display completions", "renderer.presented",
            flow: .end(vulkanContextID, frameSerial),
            ("context", vulkanContextID), ("serial", frameSerial),
            ("output", outputID), ("generation", flip.outputGeneration),
            ("submission", flip.submissionID), ("offered_ns", offeredNs),
            ("accepted_ns", flip.acceptedNs), ("acquires", UInt64(cost.clientAcquireCount)),
            ("acquire_ns", cost.latestClientAcquireNs), ("gpu_ns", cost.gpuElapsedNs),
            ("render_complete_ns", flip.renderCompleteNs))
        // Keep the device's own recording identity through presentation.
        // Elapsed queries establish no CPU-clock start time for the pass.
        for pass in cost.passes {
            Trace.report(
                track: "Vulkan pass reports", "renderer.vulkan.pass",
                ("output", outputID), ("generation", flip.outputGeneration),
                ("submission", flip.submissionID), ("serial", pass.serial),
                ("context", pass.context), ("recording", pass.recording),
                ("pass", UInt64(pass.pass)), ("passes", UInt64(cost.passes.count)),
                ("width", UInt64(pass.width)), ("height", UInt64(pass.height)),
                ("resource", pass.resource), ("elapsed_ns", pass.elapsedNs))
        }

        guard flip.time.isVblank else { return }
        let flippedNs = flip.time.timestampNs
        Trace.plot(
            "swift.renderer.frame.submit_to_pageflip_ns",
            elapsed(from: flip.acceptedNs, to: flippedNs))
        if let signal = flip.renderCompleteNs {
            Trace.plot(
                "swift.renderer.frame.render_complete_to_pageflip_ns",
                signedElapsed(from: signal, to: flippedNs))
        }
        for commitToRenderNs in clientCommitToRenderNs {
            Trace.plot(
                "swift.renderer.client_commit_to_pageflip_ns",
                saturatingSum([
                    commitToRenderNs, recordToOfferNs, elapsed(from: offeredNs, to: flippedNs),
                ]))
        }
    }
}

private func elapsed(from start: UInt64, to end: UInt64) -> UInt64 {
    end >= start ? end - start : 0
}

private func signedElapsed(from start: UInt64, to end: UInt64) -> Int64 {
    Int64(bitPattern: end &- start)
}

private func saturatingSum(_ values: [UInt64]) -> UInt64 {
    values.reduce(0) { partial, value in
        let (sum, overflow) = partial.addingReportingOverflow(value)
        return overflow ? UInt64.max : sum
    }
}

private func residual(of total: UInt64, phases: [UInt64]) -> UInt64 {
    elapsed(from: saturatingSum(phases), to: total)
}
