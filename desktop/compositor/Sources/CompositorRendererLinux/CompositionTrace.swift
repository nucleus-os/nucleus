internal import FrameExecution
import Tracy

/// What a composed frame waited for, known once it flipped.
struct CompositionCost: Equatable {
    /// How many client buffers the frame waited on.
    var clientAcquireCount: Int
    /// When the last of them signaled, where its fence tells.
    var latestClientAcquireNs: UInt64?
}

/// What a display made of a composed frame. The renderer reports the frame
/// itself, and `tools/frame-inspector.sql` joins the two by the submission.
extension RenderFrameTelemetry {
    /// Graphite finishes independently of image timing. A receipt identifies
    /// the submission, even when only a later observation can date the image.
    func traceReceipt(_ flip: ScanoutFlip, offeredNs: UInt64, cost: CompositionCost) {
        guard Trace.enabled else { return }
        let zone = Trace.beginZone("renderer.completion")
        defer { zone.end() }
        Trace.report(
            track: "Display completions", "renderer.presented",
            flow: .end(contextID, frameSerial),
            ("context", contextID), ("serial", frameSerial),
            ("output", outputID), ("generation", flip.outputGeneration),
            ("submission", flip.submissionID), ("offered_ns", offeredNs),
            ("accepted_ns", flip.acceptedNs), ("acquires", UInt64(cost.clientAcquireCount)),
            ("acquire_ns", cost.latestClientAcquireNs),
            ("render_complete_ns", flip.renderCompleteNs))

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
