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
}

/// A composed frame's telemetry as trace plots, which
/// `tools/frame-inspector.sql` reads by name.
extension RenderFrameTelemetry {
    /// Plot how the frame was drawn, inside the zone of its request.
    func traceDrawing(uploads: RenderCoreClientUploadStats) {
        Trace.plot("swift.renderer.frame.output_id", outputID)
        Trace.plot("swift.renderer.frame.serial", frameSerial)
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
        Trace.plot("swift.renderer.frame.operations", operationCount)
        Trace.plot("swift.renderer.frame.drawn_operations", drawnOperationCount)
        Trace.plot("swift.renderer.frame.passes", passCount)
        Trace.plot("swift.renderer.frame.intermediate_bytes", intermediateBytes)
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

    /// Plot how the frame, offered to its display at `offeredNs`, reached the
    /// screen. A flip without a usable time plots nothing.
    func traceFlip(_ flip: ScanoutFlip, offeredNs: UInt64, cost: CompositionCost) {
        guard Trace.enabled, flip.time.isVblank else { return }
        let flippedNs = flip.time.timestampNs
        let acceptedNs = flip.acceptedNs
        Trace.plot("swift.renderer.pageflip.output_id", outputID)
        Trace.plot("swift.renderer.pageflip.frame_serial", frameSerial)
        // Join the reported display time to presentation feedback. The trace
        // event itself is stamped later, when the display's events drain.
        Trace.plot("swift.renderer.pageflip.timestamp_ns", flippedNs)
        Trace.plot(
            "swift.renderer.frame.submit_to_pageflip_ns", elapsed(from: acceptedNs, to: flippedNs))
        Trace.plot(
            "swift.renderer.frame.client_acquire_fences", UInt64(cost.clientAcquireCount))
        Trace.plot(
            "swift.renderer.frame.client_acquire_timestamp_available",
            UInt64(cost.latestClientAcquireNs == nil ? 0 : 1))
        Trace.plot(
            "swift.renderer.frame.render_fence_timestamp_available",
            UInt64(flip.renderCompleteNs == nil ? 0 : 1))
        Trace.plot(
            "swift.renderer.frame.gpu_timestamp_available",
            UInt64(cost.gpuElapsedNs == nil ? 0 : 1))
        if let gpuElapsedNs = cost.gpuElapsedNs {
            Trace.plot("swift.renderer.frame.gpu_execution_ns", gpuElapsedNs)
        }
        if let clientAcquireNs = cost.latestClientAcquireNs {
            Trace.plot(
                "swift.renderer.frame.client_acquire_ready_after_submit_ns",
                signedElapsed(from: acceptedNs, to: clientAcquireNs))
            if let renderCompleteNs = flip.renderCompleteNs {
                Trace.plot(
                    "swift.renderer.frame.client_acquire_to_render_complete_ns",
                    signedElapsed(from: clientAcquireNs, to: renderCompleteNs))
            }
        }
        if let renderCompleteNs = flip.renderCompleteNs {
            Trace.plot(
                "swift.renderer.frame.submit_to_render_complete_ns",
                signedElapsed(from: acceptedNs, to: renderCompleteNs))
            if let gpuElapsedNs = cost.gpuElapsedNs {
                Trace.plot(
                    "swift.renderer.frame.gpu_queue_residual_ns",
                    residual(
                        of: elapsed(from: acceptedNs, to: renderCompleteNs),
                        phases: [gpuElapsedNs]))
                // The render fence's signal time ends the composition's GPU
                // work, which ran for its measured elapsed time.
                if renderCompleteNs >= gpuElapsedNs {
                    Trace.interval(
                        track: "GPU", "composite output \(outputID)",
                        start: renderCompleteNs - gpuElapsedNs, end: renderCompleteNs)
                }
            }
            Trace.plot(
                "swift.renderer.frame.render_complete_to_pageflip_ns",
                signedElapsed(from: renderCompleteNs, to: flippedNs))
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
