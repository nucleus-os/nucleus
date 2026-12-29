package import CompositorDisplayPlanning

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
    package var earliestNs: UInt64
    /// The dated refresh the target counts from; nil where none predicted one.
    package var refreshedNs: UInt64?
    /// Only a predicted refresh of a fixed grid survives as evidence for a
    /// miss, and only while the output stays on that grid.
    fileprivate var fixedGrid: UInt64?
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
    /// GPU pipelines compiled while composing the frame.
    package var compiledPipelines: UInt64 = 0
    /// When the frame was ready to commit, once it completed, if the backend
    /// could tell.
    package var readyNs: UInt64?
    /// When the desktop heard that the commit completed.
    fileprivate var completedNs: UInt64?
    /// When the frame presented; nil while nothing told.
    package fileprivate(set) var presentationNs: UInt64?
    /// The decision that fed `missedFrames`; nil where the frame had no
    /// predicted refresh to miss, or nothing told when it showed.
    package fileprivate(set) var missedDeadline: Bool?

    init(
        request: FrameRequestID, requestedNs: UInt64?, armedNs: UInt64, earliestNs: UInt64,
        refreshedNs: UInt64?, targetNs: UInt64, scheduledNs: UInt64, latchNs: UInt64
    ) {
        self.request = request
        self.requestedNs = requestedNs
        self.armedNs = armedNs
        self.earliestNs = earliestNs
        self.refreshedNs = refreshedNs
        self.targetNs = targetNs
        self.scheduledNs = scheduledNs
        self.latchNs = latchNs
    }
}

/// One output's frame clock: when its next frame presents, and when the
/// compositor must start composing it to make that presentation.
///
/// The output's display predicts its refreshes and sends the prediction with
/// each completion. A frame starts ahead of the refresh it aims at by what the
/// slowest of the last frames took to draw and submit plus the commit margin.
/// This shows the newest content that still makes that refresh. A frame asked for later
/// than that starts at once, and aims at the first refresh it makes if it takes
/// as long as the last one did. Where nothing is predicted it starts at once
/// too. At variable refresh the target is the earliest moment the panel accepts
/// after the last frame, or the moment the frame can be ready, whichever is
/// later.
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
        package let id: DisplaySubmissionID
        /// When it was composed.
        package let timing: FrameTiming
    }

    /// When the output refreshes, as its display last said.
    package private(set) var timeline: RefreshTimeline
    /// The mode's refresh period; under variable refresh, the shortest
    /// interval the panel accepts.
    package var refreshNs: UInt64 { timeline.refreshNs }
    /// Counts the grids the output has refreshed on.
    private var grid: UInt64 = 0

    /// How many recent frames the lead covers: about a second at 60 Hz, so one
    /// slow frame keeps the lead up through the motion it starts.
    package static let costWindow = 64
    /// What those frames cost, oldest first: the time from the deadline to
    /// start each until it was ready, plus work to commit it. Include timer
    /// wake-up latency and exclude time held for a presentation date or flip.
    private var costsNs: [UInt64] = []
    /// What the slowest of them cost.
    package var compositionCostNs: UInt64 { costsNs.max() ?? 0 }

    /// How long without a frame leaves an output idle.
    private static let idleNs: UInt64 = 1_000_000_000

    /// What the next frame must show.
    package private(set) var demand: RedrawReasons = []
    private var requestedNs: UInt64?
    /// When the last frame that committed nothing was composed.
    private var lastUnchangedNs: UInt64?
    /// The presentation that frame aimed at.
    private var lastUnchangedTargetNs: UInt64?
    /// The earliest time a timer wants a frame composed at or after.
    package private(set) var timerNs: UInt64?

    package struct Armed: Sendable {
        package let targetNs: UInt64
        package let tickNs: UInt64
        package let armedNs: UInt64
        package let earliestNs: UInt64
        package let refreshedNs: UInt64?
    }

    /// What must come back before the clock asks for another frame.
    package enum Credit: Sendable, Equatable {
        /// The output's binding can take the work it blocked as this request.
        case binding(FrameRequestID)
        /// The scene can be published again.
        case publication
    }

    /// Only one operation can advance. New demand and timers accumulate
    /// independently, even when the output is suspended.
    private enum Work: Sendable {
        case idle
        case armed(Armed)
        case composing(FrameTiming, RedrawReasons)
        case waiting(Credit)
        case submitted(Flight)
    }

    private var work: Work = .idle

    package var armed: Armed? {
        if case .armed(let frame) = work { return frame }
        return nil
    }

    package var composing: FrameTiming? {
        if case .composing(let timing, _) = work { return timing }
        return nil
    }

    package var composingClientUpdate: Bool {
        guard case .composing(_, let reasons) = work else { return false }
        return reasons.contains(.surfaceDamage)
            && reasons.subtracting([.surfaceDamage, .frameCallback]).isEmpty
    }

    package var awaiting: Credit? {
        if case .waiting(let credit) = work { return credit }
        return nil
    }

    package var flight: Flight? {
        if case .submitted(let flight) = work { return flight }
        return nil
    }

    private var consecutiveFailures = 0
    private var retryAfterNs: UInt64?
    /// The scene revision a submission or a proven unchanged image last
    /// showed here. Other outputs may still need the same revision.
    package private(set) var acknowledgedRevision: UInt64?
    /// The last frame that completed since the mode was set.
    package private(set) var lastCompleted: FrameTiming?
    /// Whether the output is withheld from presentation, as across a VT
    /// switch.
    package private(set) var suspended = false
    /// The serial of the last frame submitted; zero before the first.
    package private(set) var submittedSerial: UInt64 = 0
    /// The serial of the last frame presented.
    package private(set) var presentedSerial: UInt64 = 0
    /// Armed repaint deadlines consumed by this output, including requests
    /// that end unchanged or blocked. Polling the clock alone does not count.
    package private(set) var repaintWakes: UInt64 = 0
    /// Frames that presented a vblank or more later than the one they aimed
    /// at on the grid.
    package private(set) var missedFrames: UInt64 = 0

    package init(refreshNs: UInt64) {
        timeline = RefreshTimeline(refreshNs: refreshNs)
    }

    // MARK: Timing

    /// How long before the refresh it aims at a frame starts: as long as the
    /// slowest of the last `costWindow` frames took, and the commit margin.
    package var leadNs: UInt64 { allowance(for: costsNs.max()) }

    /// What a frame that starts later than that is given: as long as the last
    /// one took, and the commit margin. One slow frame alone then costs the
    /// frames after it no refresh they can make.
    private var expectedNs: UInt64 { allowance(for: costsNs.last) }

    /// Half a refresh until a frame was measured.
    private func allowance(for costNs: UInt64?) -> UInt64 {
        costNs.map { $0 &+ RefreshTimeline.commitMarginNs } ?? refreshNs / 2
    }

    /// The first presentation a frame composed no earlier than `earliest` is
    /// expected to make.
    package func target(composingNoEarlierThan earliest: UInt64) -> UInt64 {
        let committedNs = earliest &+ expectedNs
        return timeline.frameRefresh(reachedAt: committedNs) ?? committedNs
    }

    /// When a frame can start so that it aims no earlier than `targetNs`, for a
    /// commit that may not show before.
    package func startForTarget(_ targetNs: UInt64) -> UInt64 {
        targetNs - min(targetNs, expectedNs)
    }

    func schedule(composingNoEarlierThan earliest: UInt64) -> (targetNs: UInt64, tickNs: UInt64) {
        let target = target(composingNoEarlierThan: earliest)
        return (target, max(earliest, target - min(target, leadNs)))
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
            let presenting =
                lastCompleted?.completedNs.map { nowNs <= $0 || nowNs - $0 <= Self.idleNs } ?? false
            guard presenting || !demand.isEmpty || timerNs != nil else { return nil }
        }
        return schedule(composingNoEarlierThan: notBefore).tickNs
    }

    /// Whether the output has no work pending or in progress.
    package var isIdle: Bool {
        guard case .idle = work else { return false }
        return demand.isEmpty && timerNs == nil
    }

    /// Whether a frame is wanted, armed, or being composed.
    package var hasDemand: Bool {
        !demand.isEmpty || armed != nil || composing != nil
    }

    /// Whether the output is to show something new in a frame that has yet to
    /// start, and that nothing holds back.
    package var expectsFrame: Bool {
        composing == nil && awaiting == nil && !suspended && !demand.isEmpty && !copiesOnly
    }

    // MARK: Mode

    /// A new mode, whose first completion dates its timeline. Costs measured
    /// in the old mode are dropped.
    package mutating func setRefresh(_ refreshNs: UInt64, nowNs: UInt64) {
        begin(RefreshTimeline(refreshNs: refreshNs, isVariable: timeline.isVariable))
        costsNs = []
        rearm(nowNs: nowNs)
    }

    /// Nothing the output did before tells of `timeline`.
    private mutating func begin(_ timeline: RefreshTimeline) {
        self.timeline = timeline
        grid &+= 1
        lastCompleted = nil
    }

    // MARK: Demand

    /// Ask for a frame showing `reasons`, armed for the first vblank whose
    /// deadline `nowNs` has not passed.
    package mutating func request(_ reasons: RedrawReasons, nowNs: UInt64) {
        guard !reasons.isEmpty else { return }
        if !reasons.intersection([.outputChange, .recovery]).isEmpty {
            if case .waiting = work { work = .idle }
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
        if onlyCopied, !copiesOnly, case .armed = work { work = .idle }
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
        repaintWakes &+= 1
        var timing = FrameTiming(
            request: request, requestedNs: requestedNs, armedNs: frame.armedNs,
            earliestNs: frame.earliestNs, refreshedNs: frame.refreshedNs,
            targetNs: frame.targetNs, scheduledNs: frame.tickNs, latchNs: nowNs)
        if !timeline.isVariable, frame.refreshedNs != nil { timing.fixedGrid = grid }
        work = .composing(timing, demand.isEmpty ? .timer : demand)
        demand = []
        requestedNs = nil
        if let timer = timerNs, timer <= nowNs { timerNs = nil }
        return frame.targetNs
    }

    /// The frame being composed latched and published its scene.
    package mutating func sceneLatched(nowNs: UInt64) {
        guard case .composing(var timing, let reasons) = work else { return }
        timing.sceneNs = nowNs
        work = .composing(timing, reasons)
    }

    // MARK: Replies

    // Each settles the frame being composed only as the reply to its own
    // request, and returns whether it did. A reply to an abandoned request
    // changes nothing here.

    /// A model edit outside this binding cannot pay off older damage or
    /// establish visibility. Only advance from an already accepted baseline.
    package mutating func acknowledgeUnchanged(through revision: UInt64, lastChange: UInt64) {
        guard let accepted = acknowledgedRevision, accepted >= lastChange,
            composing == nil, awaiting == nil, !suspended
        else { return }
        acknowledgedRevision = revision
    }

    /// The display accepted `request` at `acceptedNs`, showing `revision`,
    /// having compiled `compiledPipelines` GPU pipelines.
    @discardableResult
    package mutating func submitted(
        _ request: FrameRequestID, as id: DisplaySubmissionID, revision: UInt64,
        acceptedNs: UInt64, compiledPipelines: UInt64
    ) -> Bool {
        guard var timing = composing, timing.request == request else { return false }
        timing.commitNs = acceptedNs
        timing.compiledPipelines = compiledPipelines
        resetRetry()
        acknowledgedRevision = revision
        submittedSerial &+= 1
        work = .submitted(Flight(id: id, timing: timing))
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
        work = .idle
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
        work = .waiting(.binding(request))
        return true
    }

    /// The scene for `request` could not be published: hold the newest work
    /// until the store has room for it.
    package mutating func publicationDenied(_ request: FrameRequestID) {
        guard composing?.request == request else { return }
        restoreDemand()
        work = .waiting(.publication)
    }

    /// `credit` came back. Credit for another request releases nothing.
    package mutating func credited(_ credit: Credit, nowNs: UInt64) {
        guard awaiting == credit else { return }
        work = .idle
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
    /// past. The new binding may drive another mode or device: its first
    /// completion dates its timeline, and its own frames say what a frame costs.
    package mutating func rebound(nowNs: UInt64) {
        restoreDemand()
        work = .idle
        acknowledgedRevision = nil
        setRefresh(refreshNs, nowNs: nowNs)
    }

    private mutating func restoreDemand() {
        guard case .composing(let timing, let reasons) = work else { return }
        demand.formUnion(reasons)
        requestedNs = timing.requestedNs ?? requestedNs
        work = .idle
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

    /// The commit identified by `id` completed, and the
    /// output refreshes as `timeline` says from here on. `readyNs` is when the
    /// frame was ready to commit. Returns the frame's timing, or nil when the
    /// commit is not the one this clock awaits.
    @discardableResult
    package mutating func completed(
        _ id: DisplaySubmissionID, readyNs: UInt64?, commitWorkNs: UInt64 = 0,
        on timeline: RefreshTimeline, nowNs: UInt64
    ) -> FrameTiming? {
        guard let flying = flight, flying.id == id else { return nil }
        var timing = flying.timing
        timing.readyNs = readyNs
        timing.completedNs = nowNs
        work = .idle
        presentedSerial = submittedSerial
        // The first frame of a mode also pays for bringing the output up. A
        // cost counts from the deadline, not the latch: a timer that wakes late
        // costs the frame as much as a slow render.
        if lastCompleted != nil, let readyNs, readyNs >= timing.scheduledNs {
            if costsNs.count == Self.costWindow { costsNs.removeFirst() }
            costsNs.append(readyNs - timing.scheduledNs + commitWorkNs)
        }
        lastCompleted = timing
        take(timeline)
        arm(nowNs: nowNs)
        return timing
    }

    /// A commit of the cursor plane alone completed, and dated the output's
    /// `timeline`. Its report can follow that of a frame completed later, whose
    /// timeline then stands, whether or not that one dates a refresh.
    package mutating func follow(_ timeline: RefreshTimeline) {
        guard !suspended, timeline.refreshNs == refreshNs,
            timeline.revision > self.timeline.revision
        else { return }
        take(timeline)
    }

    private mutating func take(_ timeline: RefreshTimeline) {
        if timeline.isVariable != self.timeline.isVariable { grid &+= 1 }
        self.timeline = timeline
    }

    /// The frame of `completed` showed at `shownNs`, which can be known only
    /// after its successor started. Returns its timing, judged against the
    /// refresh it aimed at.
    @discardableResult
    package mutating func presented(
        _ completed: FrameTiming, atNs shownNs: UInt64
    ) -> FrameTiming {
        var timing = completed
        timing.presentationNs = shownNs
        if timing.fixedGrid == grid {
            let missed = shownNs > timing.targetNs && shownNs - timing.targetNs > refreshNs / 2
            timing.missedDeadline = missed
            if missed { missedFrames &+= 1 }
        }
        if lastCompleted?.request == timing.request { lastCompleted = timing }
        return timing
    }

    /// The backend abandoned the submission before it flipped. Preserve
    /// the grid and compose its content again.
    package mutating func discarded(_ id: DisplaySubmissionID, nowNs: UInt64) {
        guard flight?.id == id else { return }
        work = .idle
        acknowledgedRevision = nil
        self.request(.surfaceDamage, nowNs: nowNs)
    }

    // MARK: Suspension

    /// Withhold the output from presentation. Its demand waits for resume;
    /// any request or commit in flight is abandoned with the pipeline.
    package mutating func suspend() {
        suspended = true
        begin(timeline.restarted(isVariable: timeline.isVariable))
        restoreDemand()
        if case .waiting = work { return }
        work = .idle
    }

    /// Present again: a frame repaints the output, and its completion dates
    /// the timeline.
    package mutating func resume(nowNs: UInt64) {
        suspended = false
        request(.recovery, nowNs: nowNs)
    }

    // MARK: Arming

    private mutating func rearm(nowNs: UInt64) {
        if case .armed = work { work = .idle }
        arm(nowNs: nowNs)
    }

    /// Arm the first frame what the clock holds asks for: demand at the next
    /// deadline, a timer at its own. An armed frame only moves earlier: a
    /// frame armed for a timer gives way to demand that arrives before it.
    private mutating func arm(nowNs: UInt64) {
        guard !suspended, consecutiveFailures <= 2 else { return }
        switch work {
        case .idle, .armed: break
        case .composing, .waiting, .submitted: return
        }
        let notBefore: UInt64
        if !demand.isEmpty {
            notBefore = max(nowNs, retryAfterNs ?? nowNs)
        } else if let timer = timerNs {
            notBefore = max(nowNs, timer)
        } else {
            return
        }
        var next = schedule(composingNoEarlierThan: notBefore)
        // An animation shows what its presentation time gives. One that changed
        // nothing for a presentation has nothing more before the next,
        // even when another output continues to animate.
        if demand.contains(.animation), demand.isSubset(of: [.animation, .screencopy]),
            let settled = lastUnchangedTargetNs,
            next.targetNs < settled &+ refreshNs
        {
            next.targetNs = settled &+ refreshNs
            next.tickNs = max(notBefore, next.targetNs - min(next.targetNs, leadNs))
        }
        if copiesOnly {
            // Nothing to latch and no vblank to catch: compose now, at the
            // output's pace when the last frame also presented nothing.
            next.tickNs = max(notBefore, lastUnchangedNs.map { $0 &+ refreshNs } ?? 0)
            next.targetNs = target(composingNoEarlierThan: next.tickNs)
        }
        if let armed, armed.tickNs <= next.tickNs { return }
        let isPredicted = timeline.predicts(from: notBefore &+ expectedNs)
        work = .armed(
            Armed(
                targetNs: next.targetNs, tickNs: next.tickNs, armedNs: nowNs, earliestNs: notBefore,
                refreshedNs: isPredicted ? timeline.refreshedNs : nil))
    }
}
