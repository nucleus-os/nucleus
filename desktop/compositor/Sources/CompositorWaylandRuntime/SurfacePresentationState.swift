import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

/// Only this binding and submission can complete its callbacks or feedback.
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
        var submissions: Set<SubmittedFrameKey> = []
        var secondary: Sample?
    }

    private var commits: [UInt64: Commit] = [:]
    private var pending: [Callback] = []
    private var submitted: [SubmittedFrameKey: [Callback]] = [:]
    private(set) var currentCommitID: UInt64 = 0
    private(set) var completedFrameCallbacks = 0
    private(set) var pacingOutput: UInt64?
    private(set) var lastCallbackNs: UInt64?
    var wantsCallback: Bool { !pending.isEmpty }
    var wantsTiming: Bool { wantsCallback || commits[currentCommitID] != nil }

    func selectOutput(_ id: UInt64?) {
        pacingOutput = id
        guard var commit = commits[currentCommitID], commit.primary != id else { return }
        // A selection already bound to a live submission survives moves.
        guard !commit.submissions.contains(where: { $0.outputID == commit.primary }) else { return }
        commit.primary = id
        commits[currentCommitID] = commit
        if let sample = commit.secondary, sample.key.outputID == id || id == nil {
            settle(currentCommitID, sample)
        }
    }

    func install(
        commitID: UInt64,
        frameCallbacks: [WaylandResourceReference<WlCallbackServer>],
        feedbacks: [WaylandResourceReference<WpPresentationFeedbackServer>]
    ) {
        pending += frameCallbacks
        let previous = currentCommitID
        currentCommitID = commitID
        settleSuperseded(previous)
        if !feedbacks.isEmpty {
            commits[commitID] = Commit(feedbacks: feedbacks, primary: pacingOutput)
        }
    }

    func takeFrameCallbacks(_ key: SubmittedFrameKey) {
        guard !pending.isEmpty, pacingOutput == nil || pacingOutput == key.outputID else { return }
        submitted[key] = pending
        pending.removeAll()
    }

    func completeFrameCallbacks(_ key: SubmittedFrameKey, timestampNs: UInt64) {
        guard let callbacks = submitted.removeValue(forKey: key) else { return }
        deliver(callbacks, timestampNs: timestampNs)
    }

    /// Only callbacks present when this unchanged frame latched can use
    /// the opportunity. New callbacks wait for another latch.
    var pendingCount: Int { pending.count }
    func completeEstimated(count: Int, timestampNs: UInt64) {
        guard submitted.isEmpty, count > 0, count <= pending.count else { return }
        let callbacks = Array(pending.prefix(count))
        pending.removeFirst(count)
        deliver(callbacks, timestampNs: timestampNs)
    }

    private func deliver(_ callbacks: [Callback], timestampNs: UInt64) {
        lastCallbackNs = timestampNs
        let timeMs = UInt32(truncatingIfNeeded: timestampNs / 1_000_000)
        for callback in callbacks {
            guard callback.handle.sendDone(callback_data: timeMs) else { continue }
            callback.destroy()
            completedFrameCallbacks += 1
        }
    }

    func returnFrameCallbacks(_ key: SubmittedFrameKey) {
        guard let callbacks = submitted.removeValue(forKey: key) else { return }
        pending = callbacks + pending
    }

    /// The frame also records views of commits without feedback. They
    /// can determine cadence and visibility without allocating a request.
    func noteSampled(_ key: SubmittedFrameKey) -> UInt64? {
        guard currentCommitID != 0 else { return nil }
        if var commit = commits[currentCommitID] {
            if commit.primary == nil { commit.primary = pacingOutput ?? key.outputID }
            commit.submissions.insert(key)
            commits[currentCommitID] = commit
        }
        return currentCommitID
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
        guard id != currentCommitID, let commit = commits[id],
            !commit.submissions.contains(where: { $0.outputID == commit.primary })
        else { return }
        if commit.secondary != nil || commit.submissions.isEmpty {
            settle(id, commit.secondary)
        }
    }

    func destroyAll() {
        for callback in pending + submitted.values.joined() { callback.destroy() }
        pending.removeAll()
        submitted.removeAll()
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
