#if os(Linux)
internal import BitmeadowRendering
internal import BitmeadowWindowClientWayland
internal import Tracy
internal import WaylandClientDispatch

/// What the compositor made of a frame's surface commit. The renderer reports
/// the frame itself, and `tools/frame-inspector.sql` joins the two by the
/// submission.
extension SubmissionIdentity {
    /// The commit that attached the frame's buffer left, or never will. A
    /// buffer is attached once for each of its release points.
    func trace(_ outcome: WaylandCommitOutcome, of use: BitmeadowSurfaceUse) {
        let code: UInt64 =
            switch outcome {
            case .committed: 1
            case .superseded: 2
            case .disconnected: 3
            }
        Trace.report(
            track: "Surface receipts", "wayland.surface.commit",
            ("context", context), ("serial", serial), ("outcome", code),
            ("buffer", UInt64(use.bufferID)), ("release_point", use.releasePoint))
    }

    /// The commit's presentation feedback arrived, or never will. The time is
    /// the compositor's, on its presentation clock, as is the `target` the
    /// frame was drawn for.
    func trace(
        _ feedback: BitmeadowSurfaceUse.Feedback, presentedNanoseconds: UInt64?, target: UInt64
    ) {
        let code: UInt64 =
            switch feedback {
            case .presented: 1
            case .discarded: 2
            case .cancelled: 3
            }
        Trace.report(
            track: "Surface receipts", "wayland.surface.feedback", flow: .end(context, serial),
            ("context", context), ("serial", serial), ("outcome", code),
            ("presented_ns", presentedNanoseconds), ("target_ns", target))
    }
}
#endif
