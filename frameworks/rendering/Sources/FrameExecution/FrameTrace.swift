import Tracy

/// A composed frame's telemetry as reports and trace plots, which
/// `tools/frame-inspector.sql` reads by name.
extension RenderFrameTelemetry {
    /// Report how the frame was drawn. Its host traces inside the zone of what
    /// asked for the frame, which is how a plot finds its request.
    package func trace(uploads: ClientUploadStats) {
        Trace.report(
            track: "Composition", "renderer.composition",
            flow: .begin(contextID, frameSerial),
            ("context", contextID), ("serial", frameSerial), ("output", outputID),
            ("operations", operationCount), ("drawn_operations", drawnOperationCount),
            ("clear_pixels", clearPixels), ("draw_pixels", drawPixels),
            ("skipped_draw_pixels", skippedDrawPixels), ("shadow_pixels", shadowPixels),
            ("passes", passCount), ("intermediate_bytes", intermediateBytes))
        if let attachments {
            Trace.report(
                track: "Composition", "renderer.attachments",
                ("context", contextID), ("serial", frameSerial),
                ("composition", attachments.composition), ("target", attachments.target),
                ("pointer_blend", attachments.pointerBlend), ("retained", attachments.retained),
                ("filtered", attachments.filtered))
        }
        if groupReadPixels > 0 {
            Trace.report(
                track: "Composition", "renderer.retained",
                ("context", contextID), ("serial", frameSerial),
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
        if let submission = timings.submission {
            Trace.plot("swift.renderer.frame.submission_resolve_ns", submission.resolveNs)
            Trace.plot("swift.renderer.frame.submission_retire_ns", submission.retireNs)
            Trace.plot("swift.renderer.frame.submission_write_ns", submission.writeNs)
            Trace.plot("swift.renderer.frame.submission_encode_ns", submission.encodeNs)
            Trace.plot("swift.renderer.frame.queue_call_ns", submission.queueCallNs)
        }
        Trace.plot("swift.renderer.frame.compiled_pipelines", compiledPipelines)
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
}

/// What `phases` leave of `total`.
private func residual(of total: UInt64, phases: [UInt64]) -> UInt64 {
    let spent: UInt64 = phases.reduce(0) { partial, phase in
        let (sum, overflow) = partial.addingReportingOverflow(phase)
        return overflow ? UInt64.max : sum
    }
    return total >= spent ? total - spent : 0
}
