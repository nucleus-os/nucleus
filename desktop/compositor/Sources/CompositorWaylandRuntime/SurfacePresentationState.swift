import Tracy
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

/// Only the matching binding and submission can complete presentation feedback.
struct SubmittedFrameKey: Hashable {
    let outputID: UInt64
    let outputGeneration: UInt64
    let submissionID: UInt64
}

/// A frame callback paces future work. Feedback proves presentation of
/// one particular commit. An estimated tick can only do the former.
@MainActor
@safe final class SurfacePresentationState {
    private typealias Callback = WaylandResourceReference<WlCallbackServer>
    private struct Sample {
        let key: SubmittedFrameKey
        let output: WlOutput?
        let timestampNs: UInt64
        let refreshNs: UInt32
        let sequence: UInt64
        let flags: WpPresentationFeedbackKind
        let variableRefresh: Bool
    }
    private struct Commit {
        let feedbacks: [WaylandResourceReference<WpPresentationFeedbackServer>]
        var primary: UInt64?
        /// The output of each frame that latched the commit and has no
        /// reply yet.
        var latches: [UInt64] = []
        var submissions: Set<SubmittedFrameKey> = []
        var secondary: Sample?

        /// Whether a frame on the primary output may still present the
        /// commit.
        var awaitsPrimary: Bool {
            latches.contains { $0 == primary }
                || submissions.contains { $0.outputID == primary }
        }
        var awaitsNothing: Bool { latches.isEmpty && submissions.isEmpty }
    }

    private var commits: [UInt64: Commit] = [:]
    /// Frame callbacks not yet done, each with the commit that asked for
    /// it, oldest first.
    private var pending: [(commitID: UInt64, callback: Callback)] = []
    private(set) var currentCommitID: UInt64 = 0
    private(set) var completedFrameCallbacks = 0
    private(set) var pacingOutput: UInt64?
    private(set) var lastCallbackNs: UInt64?
    var wantsCallback: Bool { !pending.isEmpty }
    var wantsTiming: Bool { wantsCallback || commits[currentCommitID] != nil }

    func selectOutput(_ id: UInt64?) {
        pacingOutput = id
        followPacingOutput()
    }

    /// The current commit's feedback reports the pacing output. A selection
    /// a frame there already holds survives moves.
    private func followPacingOutput() {
        guard var commit = commits[currentCommitID], commit.primary != pacingOutput,
            !commit.awaitsPrimary
        else { return }
        commit.primary = pacingOutput
        commits[currentCommitID] = commit
        if let sample = commit.secondary,
            sample.key.outputID == pacingOutput || pacingOutput == nil
        {
            settle(currentCommitID, sample)
        }
    }

    func install(
        commitID: UInt64,
        frameCallbacks: [WaylandResourceReference<WlCallbackServer>],
        feedbacks: [WaylandResourceReference<WpPresentationFeedbackServer>]
    ) {
        pending += frameCallbacks.map { (commitID, $0) }
        let previous = currentCommitID
        currentCommitID = commitID
        settleSuperseded(previous)
        if !feedbacks.isEmpty {
            commits[commitID] = Commit(feedbacks: feedbacks, primary: pacingOutput)
        }
    }

    /// Whether a commit up to `commitID` waits for a frame callback.
    func wantsCallback(through commitID: UInt64) -> Bool {
        pending.first.map { $0.commitID <= commitID } ?? false
    }

    /// A frame that latched `commitID` frees the client to start its next.
    /// Callbacks a later commit asked for wait for another latch, and only
    /// presentation feedback waits for a flip.
    func completeFrameCallbacks(through commitID: UInt64, timestampNs: UInt64) {
        let ready = Array(pending.prefix { $0.commitID <= commitID })
        guard !ready.isEmpty else { return }
        pending.removeFirst(ready.count)
        lastCallbackNs = timestampNs
        let timeMs = UInt32(truncatingIfNeeded: timestampNs / 1_000_000)
        for (_, callback) in ready {
            guard callback.handle.sendDone(callback_data: timeMs) else { continue }
            callback.destroy()
            completedFrameCallbacks += 1
        }
    }

    /// A frame for `outputID` latches the current commit, which keeps its
    /// feedback unsettled until `settleLatch`, whatever commits follow.
    func latch(outputID: UInt64) -> UInt64 {
        commits[currentCommitID]?.latches.append(outputID)
        return currentCommitID
    }

    /// The frame for `outputID` that latched `commitID` has its reply.
    /// `key` names the submission that sampled the commit, nil when none
    /// did.
    func settleLatch(of commitID: UInt64, outputID: UInt64, sampledBy key: SubmittedFrameKey?) {
        guard var commit = commits[commitID],
            let latch = commit.latches.firstIndex(of: outputID)
        else { return }
        commit.latches.remove(at: latch)
        if let key {
            if commit.primary == nil { commit.primary = pacingOutput ?? outputID }
            commit.submissions.insert(key)
        }
        commits[commitID] = commit
        if commitID == currentCommitID {
            followPacingOutput()
        } else {
            settleSuperseded(commitID)
        }
    }

    func complete(
        commitID: UInt64, key: SubmittedFrameKey, output: WlOutput?,
        timestampNs: UInt64, refreshNs: UInt32, sequence: UInt64,
        flags: WpPresentationFeedbackKind, variableRefresh: Bool
    ) {
        guard var commit = commits[commitID], commit.submissions.remove(key) != nil else { return }
        let sample = Sample(
            key: key, output: output, timestampNs: timestampNs,
            refreshNs: refreshNs, sequence: sequence, flags: flags, variableRefresh: variableRefresh
        )
        if key.outputID == commit.primary || commit.primary == nil {
            settle(commitID, sample)
            return
        }
        if timestampNs < (commit.secondary?.timestampNs ?? UInt64.max) {
            commit.secondary = sample
        }
        commits[commitID] = commit
        settleSuperseded(commitID)
    }

    func discard(commitID: UInt64, key: SubmittedFrameKey) {
        guard var commit = commits[commitID], commit.submissions.remove(key) != nil else { return }
        commits[commitID] = commit
        if key.outputID == commit.primary, let sample = commit.secondary {
            settle(commitID, sample)
        } else {
            settleSuperseded(commitID)
        }
    }

    private func settleSuperseded(_ id: UInt64) {
        guard id != currentCommitID, let commit = commits[id], !commit.awaitsPrimary
        else { return }
        if commit.secondary != nil || commit.awaitsNothing {
            if Trace.enabled && commit.secondary == nil {
                Trace.plot("frame.superseded_feedback", id)
            }
            settle(id, commit.secondary)
        }
    }

    func destroyAll() {
        for (_, callback) in pending { callback.destroy() }
        pending.removeAll()
        for id in Array(commits.keys) { settle(id, nil) }
    }

    private func settle(_ id: UInt64, _ sample: Sample?) {
        guard let commit = commits.removeValue(forKey: id) else { return }
        for feedback in commit.feedbacks where feedback.isLive {
            let handle = feedback.handle
            guard let sample else {
                handle.sendDiscarded()
                feedback.destroy()
                continue
            }
            if let output = sample.output {
                for binding in output.resources(forClient: handle.clientID) {
                    handle.sendSyncOutput(output: binding)
                }
            }
            let version = handle.version ?? 0
            var flags = sample.flags
            if version < 3 || sample.refreshNs == 0 { flags.subtract([.fixedRate, .variableRate]) }
            let seconds = sample.timestampNs / 1_000_000_000
            handle.sendPresented(
                tv_sec_hi: UInt32(truncatingIfNeeded: seconds >> 32),
                tv_sec_lo: UInt32(truncatingIfNeeded: seconds),
                tv_nsec: UInt32(sample.timestampNs % 1_000_000_000),
                refresh: sample.variableRefresh && version < 2 ? 0 : sample.refreshNs,
                seq_hi: UInt32(truncatingIfNeeded: sample.sequence >> 32),
                seq_lo: UInt32(truncatingIfNeeded: sample.sequence),
                flags: flags)
            feedback.destroy()
        }
    }
}
