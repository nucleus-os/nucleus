import WaylandProtocolTypes
import WaylandServer
import WaylandServerC
import WaylandServerDispatch

/// A surface's two presentation contracts. Frame callbacks follow visibility:
/// they wait on the surface until an output composes a frame that shows it,
/// whatever commit that frame sampled, and complete when that frame
/// presents. A frame composed before a callback's commit applied cannot
/// complete it: its presentation says nothing about when the client's next
/// frame can show. Presentation feedback is exact-content:
/// it belongs to the commit it was requested with and reports only that
/// commit's presentation, or its discard.
@MainActor
@safe final class SurfacePresentationState {
    private struct PresentedSample {
        var outputs: [WlOutput]
        var timestampNs: UInt64
        var timeMs: UInt32
        var tvSecHi: UInt32
        var tvSecLo: UInt32
        var tvNsec: UInt32
        var refreshNs: UInt32
        var seqHi: UInt32
        var seqLo: UInt32
        var flags: UInt32
    }

    private struct CommitResources {
        var feedbacks: [WaylandResourceReference<WpPresentationFeedbackServer>]
        var sampledSubmissionIDs: Set<UInt64> = []
        var presented: PresentedSample?
    }

    private var commits: [UInt64: CommitResources] = [:]
    /// Callbacks from every applied commit, waiting for a frame that shows
    /// the surface.
    private var pendingFrameCallbacks: [WaylandResourceReference<WlCallbackServer>] = []
    /// Callbacks a composed frame took, by its submission, waiting for it to
    /// present.
    private var submittedFrameCallbacks: [UInt64: [WaylandResourceReference<WlCallbackServer>]] =
        [:]
    private(set) var currentCommitID: UInt64 = 0
    private(set) var completedFrameCallbacks = 0

    func install(
        commitID: UInt64,
        frameCallbacks: [WaylandResourceReference<WlCallbackServer>],
        feedbacks:
            [WaylandResourceReference<WpPresentationFeedbackServer>]
    ) {
        pendingFrameCallbacks += frameCallbacks
        // A commit no submission sampled is superseded unseen: its feedback
        // reports the discard.
        if currentCommitID != 0,
            var superseded = commits[currentCommitID],
            superseded.sampledSubmissionIDs.isEmpty
        {
            for feedback in superseded.feedbacks {
                feedback.handle.sendDiscarded()
                feedback.destroy()
            }
            superseded.feedbacks.removeAll()
            commits[currentCommitID] = nil
        }
        currentCommitID = commitID
        commits[commitID] = CommitResources(feedbacks: feedbacks)
    }

    /// An output composed a frame that shows the surface: the frame takes
    /// every pending callback, which its presentation completes.
    func takeFrameCallbacks(submissionID: UInt64) {
        guard !pendingFrameCallbacks.isEmpty else { return }
        submittedFrameCallbacks[submissionID, default: []] += pendingFrameCallbacks
        pendingFrameCallbacks.removeAll()
    }

    /// The frame `submissionID` presented: complete the callbacks it took
    /// with the frame's time.
    func completeFrameCallbacks(submissionID: UInt64, timeMs: UInt32) {
        guard let callbacks = submittedFrameCallbacks.removeValue(forKey: submissionID)
        else { return }
        for callback in callbacks {
            guard callback.handle.sendDone(callback_data: timeMs) else { continue }
            callback.destroy()
            completedFrameCallbacks += 1
        }
    }

    func noteSampled(submissionID: UInt64) -> UInt64? {
        guard currentCommitID != 0,
            var resources = commits[currentCommitID]
        else { return nil }
        resources.sampledSubmissionIDs.insert(submissionID)
        commits[currentCommitID] = resources
        return currentCommitID
    }

    func complete(
        commitID: UInt64,
        submissionID: UInt64,
        output: WlOutput?,
        timeMs: UInt32,
        tvSecHi: UInt32,
        tvSecLo: UInt32,
        tvNsec: UInt32,
        refreshNs: UInt32,
        seqHi: UInt32,
        seqLo: UInt32,
        flags: UInt32
    ) {
        guard var resources = commits[commitID],
            resources.sampledSubmissionIDs.remove(submissionID) != nil
        else { return }
        let timestampNs =
            (UInt64(tvSecHi) << 32 | UInt64(tvSecLo))
            &* 1_000_000_000
            &+ UInt64(tvNsec)
        if var presented = resources.presented {
            if let output,
                !presented.outputs.contains(where: {
                    $0.outputId == output.outputId
                })
            {
                presented.outputs.append(output)
            }
            if timestampNs < presented.timestampNs {
                presented.timestampNs = timestampNs
                presented.timeMs = timeMs
                presented.tvSecHi = tvSecHi
                presented.tvSecLo = tvSecLo
                presented.tvNsec = tvNsec
                presented.refreshNs = refreshNs
                presented.seqHi = seqHi
                presented.seqLo = seqLo
                presented.flags = flags
            }
            resources.presented = presented
        } else {
            resources.presented = PresentedSample(
                outputs: output.map { [$0] } ?? [],
                timestampNs: timestampNs,
                timeMs: timeMs,
                tvSecHi: tvSecHi,
                tvSecLo: tvSecLo,
                tvNsec: tvNsec,
                refreshNs: refreshNs,
                seqHi: seqHi,
                seqLo: seqLo,
                flags: flags)
        }
        settleFeedbackIfReady(&resources)
        storeOrRemove(resources, commitID: commitID)
    }

    /// The frame `submissionID` will never present: the callbacks it took
    /// wait for the next frame that shows the surface.
    func returnFrameCallbacks(submissionID: UInt64) {
        guard let callbacks = submittedFrameCallbacks.removeValue(forKey: submissionID)
        else { return }
        pendingFrameCallbacks = callbacks + pendingFrameCallbacks
    }

    func discard(commitID: UInt64, submissionID: UInt64) {
        guard var resources = commits[commitID],
            resources.sampledSubmissionIDs.remove(submissionID) != nil
        else { return }
        settleFeedbackIfReady(&resources)
        storeOrRemove(resources, commitID: commitID)
    }

    func destroyAll() {
        for callback in pendingFrameCallbacks + submittedFrameCallbacks.values.joined() {
            callback.destroy()
        }
        pendingFrameCallbacks.removeAll()
        submittedFrameCallbacks.removeAll()
        for resources in commits.values {
            for feedback in resources.feedbacks {
                feedback.handle.sendDiscarded()
                feedback.destroy()
            }
        }
        commits.removeAll()
    }

    private func storeOrRemove(
        _ resources: CommitResources,
        commitID: UInt64
    ) {
        if resources.feedbacks.isEmpty,
            resources.sampledSubmissionIDs.isEmpty,
            resources.presented == nil
        {
            commits[commitID] = nil
        } else {
            commits[commitID] = resources
        }
    }

    private func settleFeedbackIfReady(
        _ resources: inout CommitResources
    ) {
        guard resources.sampledSubmissionIDs.isEmpty else { return }
        if let presented = resources.presented {
            for feedback in resources.feedbacks {
                guard feedback.isLive else { continue }
                let feedbackHandle = feedback.handle
                let client = feedbackHandle.clientID
                for output in presented.outputs {
                    for outputResource in output.resources(
                        forClient: client)
                    {
                        feedbackHandle.sendSyncOutput(output: outputResource)
                    }
                }
                // The rate flags arrived with version 3.
                var flags = WpPresentationFeedbackKind(rawValue: presented.flags)
                if (feedbackHandle.version ?? 0) < 3 {
                    flags.subtract([.fixedRate, .variableRate])
                }
                feedbackHandle.sendPresented(
                    tv_sec_hi: presented.tvSecHi,
                    tv_sec_lo: presented.tvSecLo,
                    tv_nsec: presented.tvNsec,
                    refresh: presented.refreshNs,
                    seq_hi: presented.seqHi,
                    seq_lo: presented.seqLo,
                    flags: flags)
                feedback.destroy()
            }
        } else {
            for feedback in resources.feedbacks {
                feedback.handle.sendDiscarded()
                feedback.destroy()
            }
        }
        resources.feedbacks.removeAll()
        resources.presented = nil
    }
}
