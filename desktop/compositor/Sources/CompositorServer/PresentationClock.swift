/// Why an output needs a frame.
package struct RedrawReasons: OptionSet, Sendable, Equatable {
    package let rawValue: UInt16
    package init(rawValue: UInt16) { self.rawValue = rawValue }

    package static let surfaceDamage = Self(rawValue: 1 << 0)
    package static let animation = Self(rawValue: 1 << 1)
    package static let cursor = Self(rawValue: 1 << 2)
    package static let shellOverlay = Self(rawValue: 1 << 3)
    package static let outputChange = Self(rawValue: 1 << 4)
    /// A copy of the output for a capture. It changes nothing the output
    /// shows, so a frame wanted for it alone presents nothing.
    package static let screencopy = Self(rawValue: 1 << 5)
    package static let lockTransition = Self(rawValue: 1 << 6)
    package static let recovery = Self(rawValue: 1 << 7)
    /// Work due at a time, such as a layout transaction's timeout.
    package static let timer = Self(rawValue: 1 << 8)
    package static let frameCallback = Self(rawValue: 1 << 9)
    /// A scene revision the output has not shown.
    package static let scene = Self(rawValue: 1 << 10)
}

/// Names one frame a clock asked its backend for. The desktop issues each
/// once, across every output and binding, so a late reply can settle only
/// the request it answers, never one made after it on a replaced output.
package struct FrameRequestID: Hashable, Sendable {
    package let serial: UInt64

    package init(serial: UInt64) { self.serial = serial }
}

/// When a frame was composed, against the presentation it aimed at, on
/// `CLOCK_MONOTONIC`.
package struct FrameTiming: Sendable, Equatable {
    /// The request that asked the backend for the frame.
    package let request: FrameRequestID
    /// First redraw request consumed at this tick. Timer-only frames have none.
    package var requestedNs: UInt64?
    /// When the clock selected this target and the earliest permitted start.
    package var armedNs: UInt64
    /// Anchor when the target was chosen. A later cursor event can change
    /// the output phase before this frame reaches the display.
    package var phaseNs: UInt64?
    /// Only a fixed target survives as evidence for a miss, and only
    /// while the output stays on the grid on which we issued it.
    fileprivate var fixedGrid: UInt64?
    package var earliestNs: UInt64
    /// Last eligible start for the preceding vblank, if the grid skipped it.
    package var previousCutoffNs: UInt64?
    /// The presentation the frame aimed at.
    package var targetNs: UInt64
    /// When the clock meant composition to start: the repaint deadline.
    package var scheduledNs: UInt64
    /// When composition started.
    package var latchNs: UInt64
    /// When the scene was latched and published, before rendering.
    package var sceneNs: UInt64?
    /// When the frame was committed to the display.
    package var commitNs: UInt64?
    /// How the display took the frame.
    package var path = FramePath.composed
    /// GPU pipelines compiled while composing the frame.
    package var compiledPipelines: UInt64 = 0
    /// When the frame was ready to flip, once it presented, if the backend
    /// could tell.
    package var readyNs: UInt64?
    /// Primary completion is activity even when visibility is unknown.
    fileprivate var completionNs: UInt64?
    /// When the frame presented. A receipt alone leaves this unknown.
    package fileprivate(set) var presentationNs: UInt64?
    /// The decision that fed missedFrames. Only an image on the same
    /// fixed grid as its issued target has a deadline to judge.
    package fileprivate(set) var missedDeadline: Bool?

    init(
        request: FrameRequestID, requestedNs: UInt64?, armedNs: UInt64, earliestNs: UInt64,
        previousCutoffNs: UInt64?, targetNs: UInt64, scheduledNs: UInt64, latchNs: UInt64
    ) {
        self.request = request
        self.requestedNs = requestedNs
        self.armedNs = armedNs
        self.earliestNs = earliestNs
        self.previousCutoffNs = previousCutoffNs
        self.targetNs = targetNs
        self.scheduledNs = scheduledNs
        self.latchNs = latchNs
    }
}

/// How an output's image reached it, which decides what work a frame costs.
package enum FramePath: CaseIterable, Sendable, Equatable {
    /// Drawn whole.
    case composed
    /// A client's buffer, beneath a drawn picture of what covers it.
    case covered
    /// A client's buffer alone.
    case direct
}

/// What the recent frames of one path cost, from the deadline to start each
/// until it was ready to flip.
struct FrameCosts: Sendable {
    /// The recent costs, oldest overwritten.
    private var recentNs: [UInt64] = []
    /// Finalization spikes can recur 128 presentations apart. Keep the
    /// preceding window for wake-up only. It cannot defer newly ready work
    /// to another vblank, or delay a variable-refresh presentation.
    private var previousNs: [UInt64] = []
    /// Where the next cost is written in `recentNs`.
    private var nextIndex = 0
    /// A just-observed expensive frame needs its full allowance immediately.
    /// Once cheaper work succeeds, require a second observation before one
    /// outlier can keep rejecting ready damage. Wake-up still covers the max.
    private(set) var historyNs: UInt64 = 0
    /// After a quiet second, keep the old costs for waking and for the
    /// first target. Cap admission at the peak since idle or recovery,
    /// plus the margin. The historical estimate can still be cheaper.
    private var burstPeakNs: UInt64?

    var count: Int { recentNs.count }
    var longestNs: UInt64 { recentNs.max() ?? 0 }
    var longestToWakeForNs: UInt64 { max(longestNs, previousNs.max() ?? 0) }
    var admissionNs: UInt64 {
        guard let peak = burstPeakNs else { return historyNs }
        let margin = PresentationClock.commitMarginNs
        return min(historyNs, peak + min(margin, UInt64.max - peak))
    }

    /// The longest of the last four costs when each took longer than a
    /// refresh, and nil otherwise. No start makes the next vblank then. One
    /// slow frame alone says nothing about the frame after it.
    func sustainedOverrunNs(refreshNs: UInt64) -> UInt64? {
        let recent = latest(4)
        guard let least = recent.min(), least > refreshNs else { return nil }
        return recent.max()
    }

    /// The last `count` costs, or none while there are fewer.
    private func latest(_ count: Int) -> [UInt64] {
        guard recentNs.count >= count else { return [] }
        let window = PresentationClock.costWindow
        return (1...count).map { recentNs[(nextIndex + window - $0) % window] }
    }

    mutating func endBurst() { burstPeakNs = nil }

    mutating func record(_ costNs: UInt64, startsBurst: Bool, refreshNs: UInt64) {
        let window = PresentationClock.costWindow
        if recentNs.count < window {
            recentNs.append(costNs)
        } else {
            let retiring = recentNs[nextIndex]
            if previousNs.count < window {
                previousNs.append(retiring)
            } else {
                previousNs[nextIndex] = retiring
            }
            recentNs[nextIndex] = costNs
        }
        nextIndex = (nextIndex + 1) % window
        var largest: UInt64 = 0
        var second: UInt64 = 0
        for sample in recentNs {
            second = max(second, min(largest, sample))
            largest = max(largest, sample)
        }
        historyNs = max(second, costNs)
        if startsBurst {
            burstPeakNs = costNs
        } else if let peak = burstPeakNs {
            burstPeakNs = recoveredPeak(after: peak, refreshNs: refreshNs) ?? max(peak, costNs)
        }
    }

    /// Cold GPU work can take a whole refresh, then fall to a fraction
    /// of one. Require four consecutive cheap samples before retiring
    /// that peak for admission. Keep all samples for the wake deadline.
    private func recoveredPeak(after peak: UInt64, refreshNs: UInt64) -> UInt64? {
        guard peak >= refreshNs, let slowest = latest(4).max(), slowest <= refreshNs / 4
        else { return nil }
        return slowest
    }
}

/// One output's frame clock: when its next frame presents, and when the
/// compositor must start composing it to make that presentation.
///
/// The clock keeps the output's vblank grid: the mode's period, phased by
/// each flip's kernel timestamp. A timer wakes the compositor ahead of the
/// vblank by the longest recent composition plus a margin. Ready work on
/// an idle output can spend that wake-up margin to make the same vblank.
/// A commit that misses the latch waits for the next frame.
/// Under variable refresh the target is
/// the earliest moment the panel accepts after the last flip, or the moment
/// the frame can be ready, whichever is later.
///
/// A frame wanted only for a capture has no vblank to catch: it composes at
/// once, and no sooner than a refresh after the last frame that presented
/// nothing, so captures of a still output keep the output's pace. Demand to
/// show something moves it to that demand's deadline.
///
/// Every time is an argument, on `CLOCK_MONOTONIC`, so the clock behaves
/// identically under a session's time and a test's stepped time.
package struct PresentationClock: Sendable {
    /// A composed frame between its commit and its flip. KMS takes one
    /// commit per CRTC in flight. The display moves the cursor plane alone
    /// on its own, between frames.
    package struct Flight: Sendable, Equatable {
        package let serial: UInt64
        /// When it was composed.
        package let timing: FrameTiming
    }

    /// The time between a frame's commit and the vblank it must catch,
    /// beyond its composition.
    package static let commitMarginNs: UInt64 = 1_000_000

    /// The mode's refresh period; under variable refresh, the shortest
    /// interval the panel accepts.
    package private(set) var refreshNs: UInt64
    /// Whether the output presents when a frame is ready rather than on the
    /// mode's fixed grid.
    package private(set) var variableRefresh = false
    /// The latest flip's timestamp, which phases the grid. Nil until the
    /// first flip after a mode is set.
    package private(set) var lastFlipNs: UInt64?
    private var grid: UInt64 = 0
    private var refreshEstimateNs: UInt64?
    package private(set) var imageErrorNs: UInt64?
    /// On the observed fixed grid the acknowledged primary can still be
    /// waiting for its first scan. Reserve at most one opportunity. The
    /// receipt neither phases the grid nor earns presentation credit.
    private var primaryReceiptNs: UInt64?

    /// The display thread orders observations within the live binding.
    /// Only an image establishes presentation history. A sequence after
    /// idle can phase the next plan without reviving the previous burst.
    package mutating func observePhase(atNs time: UInt64, imageErrorNs: UInt64?, nowNs: UInt64) {
        guard !suspended, !variableRefresh, time > lastFlipNs ?? 0,
            time >= refreshEstimateNs ?? 0
        else { return }
        if let imageErrorNs {
            guard nowNs >= time, nowNs - time >= imageErrorNs, nowNs - time <= Self.idleNs
            else { return }
            lastFlipNs = time
            self.imageErrorNs = imageErrorNs
            refreshEstimateNs = nil
            // Completion can arm a successor before visibility arrives.
            // Rephase only work that has not become due yet.
            if let armed, armed.tickNs > nowNs { rearm(nowNs: nowNs) }
        } else {
            refreshEstimateNs = time
        }
    }

    private func phase(at now: UInt64) -> UInt64? {
        guard !variableRefresh, let estimate = refreshEstimateNs, estimate > lastFlipNs ?? 0,
            now >= estimate, now - estimate <= Self.idleNs
        else {
            if imageErrorNs != nil, let anchor = lastFlipNs, now > anchor,
                now - anchor > Self.idleNs
            {
                return nil
            }
            return lastFlipNs
        }
        return estimate
    }
    /// How many recent frames' composition costs the lead covers: about a
    /// second at 60 Hz, so one slow frame keeps the lead up through the
    /// motion it starts.
    package static let costWindow = 64
    /// What each path's recent frames cost. A path keeps its costs while
    /// another shows the output, so a cheap direct frame never shortens the
    /// lead of the composition that follows it.
    private var costs: [FramePath: FrameCosts] = [:]
    /// The path the display last took, which the next frame is expected to
    /// take too.
    package private(set) var path = FramePath.composed
    private var pathCosts: FrameCosts { costs[path] ?? FrameCosts() }
    /// The longest deadline-to-flip-ready time among the path's last
    /// `costWindow` frames: what a frame must be composed ahead of its vblank
    /// for, the timer's wake-up latency and the display's commit included.
    package var compositionCostNs: UInt64 { pathCosts.longestNs }
    package var admissionCostNs: UInt64 { pathCosts.admissionNs }

    private static let idleNs: UInt64 = 1_000_000_000

    private func followsIdle(_ start: UInt64) -> Bool {
        guard let completion = lastCompleted?.completionNs, start > completion else { return false }
        return start - completion > Self.idleNs
    }

    /// What the next frame must show.
    package private(set) var demand: RedrawReasons = []
    private var requestedNs: UInt64?
    /// When the last frame that committed nothing was composed.
    private var lastUnchangedNs: UInt64?
    /// The presentation that frame aimed at.
    private var lastUnchangedTargetNs: UInt64?
    /// The earliest time a timer wants a frame composed at or after.
    package private(set) var timerNs: UInt64?
    /// The armed frame: the presentation it aims at and when to compose it.
    package private(set) var armed:
        (
            targetNs: UInt64, tickNs: UInt64, armedNs: UInt64, earliestNs: UInt64,
            previousCutoffNs: UInt64?, phaseNs: UInt64?
        )?
    /// The frame being composed: its request, when it latched and what it
    /// aims at. Only a reply to that request settles it.
    package private(set) var composing: FrameTiming?
    private var composingDemand: RedrawReasons = []
    package var composingClientUpdate: Bool {
        composingDemand.contains(.surfaceDamage)
            && composingDemand.subtracting([.surfaceDamage, .frameCallback]).isEmpty
    }
    /// What must come back before the clock asks for another frame.
    package enum Credit: Sendable, Equatable {
        /// The output's binding can take the work it blocked as this request.
        case binding(FrameRequestID)
        /// The scene can be published again.
        case publication
    }
    package private(set) var awaiting: Credit?
    private var consecutiveFailures = 0
    private var retryAfterNs: UInt64?
    /// The scene revision a submission or a proven unchanged image last
    /// showed here. Other outputs may still need the same revision.
    package private(set) var acknowledgedRevision: UInt64?
    /// The last primary completion, independent of cursor and phase updates.
    package private(set) var lastCompleted: FrameTiming?
    /// The commit awaiting its flip.
    package private(set) var flight: Flight?
    /// Whether the output is withheld from presentation, as across a VT
    /// switch.
    package private(set) var suspended = false
    /// The serial of the last frame submitted; zero before the first.
    package private(set) var submittedSerial: UInt64 = 0
    /// The serial of the last frame presented.
    package private(set) var presentedSerial: UInt64 = 0
    /// Frames that presented a vblank or more later than the one they aimed
    /// at on the grid.
    package private(set) var missedFrames: UInt64 = 0

    package init(refreshNs: UInt64) {
        self.refreshNs = max(refreshNs, 1)
    }

    // MARK: Timing

    /// On a phased fixed display, work arriving in the wake-up margin
    /// can start immediately. Reserve the measured cost with the commit
    /// margin as a floor. Keep one margin of tolerance after the previous
    /// flip even when the last composition overran a full refresh.
    var targetLeadNs: UInt64 { selectionLead(at: lastCompleted?.completionNs ?? 0) }

    /// Invert the lead for timestamped updates. When the interval straddles
    /// idle, the longer historical allowance starts only after that boundary.
    package func startForTarget(_ targetNs: UInt64) -> UInt64 {
        let lead = targetLeadNs
        let start = targetNs - min(targetNs, lead)
        guard followsIdle(start), let completion = lastCompleted?.completionNs else { return start }
        let idleLead = selectionLead(at: start)
        return max(completion + Self.idleNs + 1, targetNs - min(targetNs, idleLead))
    }

    private func selectionLead(at start: UInt64) -> UInt64 {
        let most = refreshNs - min(Self.commitMarginNs, refreshNs / 2)
        if !variableRefresh, lastCompleted != nil {
            // Aim where the frame can present, so it is drawn for the time it
            // shows at, rather than at a vblank it always misses.
            if let overrun = pathCosts.sustainedOverrunNs(refreshNs: refreshNs) { return overrun }
            let cost = followsIdle(start) ? pathCosts.historyNs : admissionCostNs
            return min(max(Self.commitMarginNs, cost), most)
        }
        return min(desiredLeadNs, most)
    }

    private var desiredLeadNs: UInt64 {
        let cost = compositionCostNs
        return cost + min(Self.commitMarginNs, UInt64.max - cost)
    }

    /// A fixed target may use the entire interval after the preceding
    /// vblank. Do not spend the late-wakeup tolerance waiting when a frame
    /// already needs that time. VRR and unphased outputs have no such grid.
    package var leadNs: UInt64 {
        if variableRefresh || lastCompleted == nil { return targetLeadNs }
        if let overrun = pathCosts.sustainedOverrunNs(refreshNs: refreshNs) {
            return overrun + min(Self.commitMarginNs, UInt64.max - overrun)
        }
        let cost = min(refreshNs, pathCosts.longestToWakeForNs)
        let measured = cost + min(Self.commitMarginNs, refreshNs - cost)
        // Bring-up is excluded and the next flip can be an empty repaint.
        // Split the interval between collecting damage and composing until
        // two samples exist. Never advance the cutoff for new damage or
        // keep waking early on a backend without readiness timestamps.
        if pathCosts.count < 2, lastCompleted?.readyNs != nil {
            return max(measured, refreshNs / 2)
        }
        return measured
    }

    func schedule(composingNoEarlierThan earliest: UInt64, ready: Bool = true)
        -> (targetNs: UInt64, tickNs: UInt64)
    {
        let target = target(composingNoEarlierThan: earliest)
        // Warm costs can underestimate the first frame after idle. Give
        // ready work the selected refresh interval, never an earlier one.
        let useFullInterval =
            ready && !variableRefresh && followsIdle(earliest) && lastCompleted?.readyNs != nil
        return (target, max(earliest, target - min(target, useFullInterval ? refreshNs : leadNs)))
    }

    /// When the clock next composes a frame, nil when nothing is armed.
    package var nextTickNs: UInt64? { armed?.tickNs }

    /// The earliest the output's next frame can start composing, from
    /// `nowNs`: now while one composes, else its armed deadline, else the
    /// deadline a frame asked for now would get after the flip in flight.
    /// Nil while the output is withheld, or when it wants nothing and has
    /// presented nothing for a second.
    package func nextCompositionNs(nowNs: UInt64) -> UInt64? {
        guard !suspended else { return nil }
        if composing != nil { return nowNs }
        if let armed { return armed.tickNs }
        var notBefore = nowNs
        if let flight {
            notBefore = max(nowNs, flight.timing.targetNs)
        } else {
            let presenting = lastCompleted != nil && !followsIdle(nowNs)
            guard presenting || !demand.isEmpty || timerNs != nil else { return nil }
        }
        return schedule(composingNoEarlierThan: notBefore).tickNs
    }

    /// Whether the output has nothing to compose, compose, or present.
    package var isIdle: Bool {
        demand.isEmpty && timerNs == nil && armed == nil && composing == nil
            && flight == nil
    }

    /// Whether a frame is wanted, armed, or being composed.
    package var hasDemand: Bool {
        !demand.isEmpty || armed != nil || composing != nil
    }

    /// The first presentation a frame composed no earlier than `notBeforeNs`
    /// can make.
    package func target(composingNoEarlierThan notBeforeNs: UInt64) -> UInt64 {
        let earliest = notBeforeNs &+ selectionLead(at: notBeforeNs)
        guard let phase = phase(at: notBeforeNs) else { return earliest }
        if variableRefresh { return max(earliest, phase &+ refreshNs) }
        guard earliest > phase else { return phase &+ refreshNs }
        let periods = (earliest - phase + refreshNs - 1) / refreshNs
        let candidate = phase &+ periods &* refreshNs
        if let receipt = primaryReceiptNs, phase <= receipt, candidate > receipt,
            candidate - receipt <= refreshNs
        {
            return candidate &+ refreshNs
        }
        return candidate
    }

    // MARK: Mode

    /// A new mode: its period replaces the old one, the grid waits for the
    /// next flip to phase it, and costs measured in the old mode are dropped.
    package mutating func setRefresh(_ refreshNs: UInt64, nowNs: UInt64) {
        let refreshNs = max(refreshNs, 1)
        guard refreshNs != self.refreshNs else { return }
        self.refreshNs = refreshNs
        grid &+= 1
        lastCompleted = nil
        primaryReceiptNs = nil
        costs = [:]
        imageErrorNs = nil
        refreshEstimateNs = nil
        lastFlipNs = nil
        rearm(nowNs: nowNs)
    }

    /// Present on the mode's fixed grid, or as soon as a frame is ready.
    package mutating func setVariableRefresh(_ enabled: Bool, nowNs: UInt64) {
        guard enabled != variableRefresh else { return }
        endBursts()
        variableRefresh = enabled
        grid &+= 1
        primaryReceiptNs = nil
        if imageErrorNs != nil { lastFlipNs = nil }
        imageErrorNs = nil
        refreshEstimateNs = nil
        rearm(nowNs: nowNs)
    }

    // MARK: Demand

    /// Ask for a frame showing `reasons`, armed for the first vblank whose
    /// deadline `nowNs` has not passed.
    package mutating func request(_ reasons: RedrawReasons, nowNs: UInt64) {
        guard !reasons.isEmpty else { return }
        if !reasons.intersection([.outputChange, .recovery]).isEmpty {
            awaiting = nil
            resetRetry()
        } else if consecutiveFailures > 2,
            !reasons.intersection([.surfaceDamage, .lockTransition, .shellOverlay, .cursor]).isEmpty
        {
            resetRetry()
        }
        if demand.isEmpty { requestedNs = nowNs }
        let onlyCopied = copiesOnly
        demand.formUnion(reasons)
        // A frame armed for a capture alone now has something to show, and
        // composes at the deadline that latches it.
        if onlyCopied, !copiesOnly { armed = nil }
        arm(nowNs: nowNs)
    }

    /// Whether the demand is for a capture alone, whose frame presents
    /// nothing.
    private var copiesOnly: Bool {
        !demand.isEmpty && RedrawReasons.screencopy.isSuperset(of: demand)
    }

    /// Ask for a frame composed at the first deadline at or after `atNs`.
    package mutating func wake(atNs: UInt64, nowNs: UInt64) {
        timerNs = min(timerNs ?? .max, atNs)
        arm(nowNs: nowNs)
    }

    /// Compose the armed frame as `request` if its deadline has come.
    /// Returns the presentation it aims at.
    package mutating func tick(nowNs: UInt64, as request: FrameRequestID) -> UInt64? {
        guard let frame = armed, nowNs >= frame.tickNs else { return nil }
        armed = nil
        composing = FrameTiming(
            request: request, requestedNs: requestedNs, armedNs: frame.armedNs,
            earliestNs: frame.earliestNs,
            previousCutoffNs: frame.previousCutoffNs, targetNs: frame.targetNs,
            scheduledNs: frame.tickNs, latchNs: nowNs)
        composing?.phaseNs = frame.phaseNs
        if !variableRefresh, frame.phaseNs != nil { composing?.fixedGrid = grid }
        composingDemand = demand.isEmpty ? .timer : demand
        demand = []
        requestedNs = nil
        if let timer = timerNs, timer <= nowNs { timerNs = nil }
        return frame.targetNs
    }

    /// The frame being composed latched and published its scene.
    package mutating func sceneLatched(nowNs: UInt64) {
        composing?.sceneNs = nowNs
    }

    // MARK: Replies

    // Each settles the frame being composed only as the reply to its own
    // request, and returns whether it did. A reply to an abandoned request
    // changes nothing here.

    /// The display accepted `request` at `acceptedNs`, showing `revision`,
    /// by `path`, having compiled `compiledPipelines` GPU pipelines.
    @discardableResult
    package mutating func submitted(
        _ request: FrameRequestID, revision: UInt64, path: FramePath, acceptedNs: UInt64,
        compiledPipelines: UInt64
    ) -> Bool {
        guard var timing = composing, timing.request == request else { return false }
        timing.path = path
        timing.commitNs = acceptedNs
        timing.compiledPipelines = compiledPipelines
        resetRetry()
        composing = nil
        self.path = path
        acknowledgedRevision = revision
        submittedSerial &+= 1
        flight = Flight(serial: submittedSerial, timing: timing)
        return true
    }

    /// A proven unchanged frame leaves the output showing its latest flip,
    /// which is also what `revision` shows.
    @discardableResult
    package mutating func unchanged(
        _ request: FrameRequestID, revision: UInt64, nowNs: UInt64
    ) -> Bool {
        guard let unchanged = composing, unchanged.request == request else { return false }
        resetRetry()
        composing = nil
        acknowledgedRevision = revision
        lastUnchangedNs = unchanged.latchNs
        lastUnchangedTargetNs = unchanged.targetNs
        arm(nowNs: nowNs)
        return true
    }

    /// Hold the newest work until the binding returns the credit `request`
    /// lacked. Requests coalesce even when the tree continues to animate on
    /// other outputs.
    @discardableResult
    package mutating func blocked(_ request: FrameRequestID) -> Bool {
        guard composing?.request == request else { return false }
        restoreDemand()
        awaiting = .binding(request)
        return true
    }

    /// The scene for `request` could not be published: hold the newest work
    /// until the store has room for it.
    package mutating func publicationDenied(_ request: FrameRequestID) {
        guard composing?.request == request else { return }
        restoreDemand()
        awaiting = .publication
    }

    /// `credit` came back. Credit for another request releases nothing.
    package mutating func credited(_ credit: Credit, nowNs: UInt64) {
        guard awaiting == credit else { return }
        awaiting = nil
        arm(nowNs: nowNs)
    }

    /// No flip will arrive. Permit two autonomous retries on successive
    /// refresh opportunities, then wait for new input or device recovery.
    @discardableResult
    package mutating func retry(_ request: FrameRequestID, nowNs: UInt64) -> Bool {
        guard composing?.request == request else { return false }
        restoreDemand()
        consecutiveFailures += 1
        retryAfterNs = nowNs &+ refreshNs
        arm(nowNs: nowNs)
        return true
    }

    /// The output's binding was replaced. The request, the flip and the
    /// credit the old one still owes settle nothing here: the new one has
    /// shown no frame, and what the old one was composing is wanted again. A
    /// frame armed before the change aims at a presentation that may be long
    /// past. The new binding may drive another mode or device: its first flip
    /// phases the grid, and its own frames say what a frame costs.
    package mutating func rebound(nowNs: UInt64) {
        restoreDemand()
        awaiting = nil
        flight = nil
        acknowledgedRevision = nil
        grid &+= 1
        lastCompleted = nil
        lastFlipNs = nil
        primaryReceiptNs = nil
        imageErrorNs = nil
        refreshEstimateNs = nil
        costs = [:]
        path = .composed
        rearm(nowNs: nowNs)
    }

    private mutating func restoreDemand() {
        guard let composing else { return }
        demand.formUnion(composingDemand)
        composingDemand = []
        requestedNs = composing.requestedNs ?? requestedNs
        self.composing = nil
    }

    private mutating func endBursts() {
        for path in FramePath.allCases { costs[path]?.endBurst() }
    }

    private mutating func resetRetry() {
        consecutiveFailures = 0
        retryAfterNs = nil
    }

    // MARK: Flips

    /// Whether the commit in flight is the frame composed for `request`.
    package func awaitsFlip(of request: FrameRequestID) -> Bool {
        flight?.timing.request == request
    }

    /// The frame committed for `request` presented at `presentationNs`.
    /// `readyNs` is when it was ready to flip: its commit, or its render's
    /// completion if later. Returns the frame's timing, or nil when the
    /// flip is not the one this clock awaits.
    @discardableResult
    package mutating func presented(
        _ request: FrameRequestID, atNs presentationNs: UInt64, readyNs: UInt64?, nowNs: UInt64,
        receiptOnly: Bool = false
    ) -> FrameTiming? {
        guard let flying = flight, flying.timing.request == request else { return nil }
        let serial = flying.serial
        var timing = flying.timing
        let scheduledNs = timing.scheduledNs
        timing.readyNs = readyNs
        timing.completionNs = presentationNs
        flight = nil
        presentedSerial = max(presentedSerial, serial)
        // Exclude bring-up once. Subsequent primary readiness measures
        // work even if no image ever established phase.
        let startsBurst = followsIdle(timing.earliestNs)
        primaryReceiptNs =
            receiptOnly && !variableRefresh && (imageErrorNs != nil || refreshEstimateNs != nil)
            ? presentationNs : nil
        if !receiptOnly {
            accountPresentation(&timing, atNs: presentationNs)
            lastFlipNs = presentationNs
            imageErrorNs = nil
        }
        if lastCompleted != nil, let readyNs, readyNs >= scheduledNs {
            // From the deadline, not the latch: a timer that wakes late
            // costs the frame as much as a slow render.
            let costNs = readyNs - scheduledNs
            costs[timing.path, default: FrameCosts()].record(
                costNs, startsBurst: !variableRefresh && startsBurst, refreshNs: refreshNs)
        } else {
            endBursts()
        }
        lastCompleted = timing
        arm(nowNs: nowNs)
        return timing
    }

    /// The binding consumed the completion exactly once and later matched
    /// its image. Charge the original target even if a successor has flown.
    /// Phase and ownership have already been handled independently.
    @discardableResult
    package mutating func imagePresented(
        _ completed: FrameTiming, atNs active: UInt64
    ) -> FrameTiming {
        var timing = completed
        accountPresentation(&timing, atNs: active)
        if lastCompleted?.request == timing.request {
            primaryReceiptNs = nil
            lastCompleted = timing
        }
        return timing
    }

    private mutating func accountPresentation(_ timing: inout FrameTiming, atNs active: UInt64) {
        timing.presentationNs = active
        guard timing.fixedGrid == grid else { return }
        let missed = active > timing.targetNs && active - timing.targetNs > refreshNs / 2
        timing.missedDeadline = missed
        if missed { missedFrames &+= 1 }
    }

    /// The backend abandoned the submission before it flipped. Preserve
    /// the grid and compose its content again.
    package mutating func discarded(_ request: FrameRequestID, nowNs: UInt64) {
        guard flight?.timing.request == request else { return }
        flight = nil
        acknowledgedRevision = nil
        self.request(.surfaceDamage, nowNs: nowNs)
    }

    // MARK: The cursor

    /// The display flipped its cursor plane alone at `presentationNs`, which
    /// phases the grid as a frame's flip does.
    package mutating func cursorPresented(atNs presentationNs: UInt64) {
        guard presentationNs > lastFlipNs ?? 0 else { return }
        lastFlipNs = presentationNs
    }

    // MARK: Suspension

    /// Withhold the output from presentation. Its demand waits for resume;
    /// any request or commit in flight is abandoned with the pipeline.
    package mutating func suspend() {
        suspended = true
        grid &+= 1
        lastCompleted = nil
        primaryReceiptNs = nil
        imageErrorNs = nil
        refreshEstimateNs = nil
        armed = nil
        restoreDemand()
        flight = nil
    }

    /// Present again: the grid waits for the first flip, and a frame repaints
    /// the output.
    package mutating func resume(nowNs: UInt64) {
        suspended = false
        endBursts()
        lastFlipNs = nil
        request(.recovery, nowNs: nowNs)
    }

    // MARK: Arming

    private mutating func rearm(nowNs: UInt64) {
        armed = nil
        arm(nowNs: nowNs)
    }

    /// Arm the first frame what the clock holds asks for: demand at the next
    /// deadline, a timer at its own. An armed frame only moves earlier: a
    /// frame armed for a timer gives way to demand that arrives before it.
    private mutating func arm(nowNs: UInt64) {
        guard !suspended, composing == nil, flight == nil,
            awaiting == nil, consecutiveFailures <= 2
        else { return }
        let notBefore: UInt64
        if !demand.isEmpty {
            notBefore = max(nowNs, retryAfterNs ?? nowNs)
        } else if let timer = timerNs {
            notBefore = max(nowNs, timer)
        } else {
            return
        }
        var next = schedule(
            composingNoEarlierThan: notBefore, ready: !demand.isEmpty && !copiesOnly)
        // An animation shows what its presentation time gives. One that changed
        // nothing for a presentation has nothing more for it.
        if demand == .animation, let settled = lastUnchangedTargetNs, next.targetNs <= settled {
            next.targetNs = settled &+ refreshNs
            next.tickNs = max(notBefore, next.targetNs - min(next.targetNs, leadNs))
        }
        if copiesOnly {
            // Nothing to latch and no vblank to catch: compose now, at the
            // output's pace when the last frame also presented nothing.
            let paced = lastUnchangedNs.map { $0 &+ refreshNs } ?? notBefore
            next.tickNs = min(next.tickNs, max(notBefore, paced))
        }
        if let armed, armed.tickNs <= next.tickNs { return }
        // The previous target can fall on the other side of the idle
        // boundary. Its cutoff is the last start before we advance past it.
        var cutoff: UInt64?
        let reference = phase(at: notBefore)
        if !variableRefresh, let phase = reference, next.targetNs > phase,
            next.targetNs - phase > refreshNs
        {
            cutoff = startForTarget(next.targetNs - refreshNs + 1) - 1
        }
        armed = (next.targetNs, next.tickNs, nowNs, notBefore, cutoff, reference)
    }
}
