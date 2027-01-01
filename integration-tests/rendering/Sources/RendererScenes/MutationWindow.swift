import Foundation
import MutationScenes
package import BitmeadowUI
import BitmeadowPresentation
import BitmeadowSynchronization

/// A single window. Only the list changes during the measured span.
@MainActor
package final class MutationWindow: View {
    package enum Variant: String {
        case small = "mutation-small"
        case large = "mutation-large"
        case rows = "mutation-rows"
        case plain = "mutation-plain"
        case motion = "mutation-motion"
        case scroll = "mutation-scroll"
        case single = "mutation-single"

        var count: Int { self == .scroll ? 24 : (self == .rows ? 10 : 4) }
        var steps: Int {
            switch self {
            case .scroll: 720
            case .single: 1
            default: 360
            }
        }
    }

    private typealias Change = MutationList.Change
    private struct Edit {
        let change: Change
        let start: UInt64
        var published: UInt64?
        var layout = MutationList.Work()
        var publication = ViewPublicationMetrics()
    }

    private static let mixed: [Change] = [.text, .wrap, .move]
    private let changes: [Change]
    private let structural = CommandLine.arguments.contains("--structural")
    private let resume = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    private let variant: Variant
    private let list: MutationList
    private var movement: FrameRequest?
    private var frames = 0
    private var settled = 0
    private var returnAfterEntry = CommandLine.arguments.contains("--returned")
    private var originalSize: Size?
    private var size = Size.zero
    private var warmup = 18
    private var edits: [Edit] = []
    private var idle = false
    private var cpuStart: UInt64?
    private var cpuSpent: UInt64?
    private var resumed: UInt64?
    private var idleCPU: UInt64?
    private var stayedVisible = true
    private let history = Lock(WindowFrameHistory(capacity: 1024))

    package init(_ variant: Variant) {
        self.variant = variant
        switch variant {
        case .motion: changes = [.move]
        case .single: changes = [.text]
        case .scroll: changes = [.text, .move]
        default: changes = Self.mixed
        }
        list = MutationList(
            side: variant == .large ? 100 : 10, count: variant.count, glass: variant != .plain,
            scrolling: variant == .scroll)
        super.init()
        backgroundColor = Color(0.09, 0.10, 0.12, 1)
        addSubview(list)
        edits.reserveCapacity(variant.steps)
        signal(SIGUSR1, SIG_IGN)
        resume.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.structural {
                    self.resumed = DispatchTime.now().uptimeNanoseconds
                    self.mark("moves")
                    self.cpuStart = self.processTime()
                }
                self.start()
            }
        }
        resume.resume()
        WindowFrameProbe.capture = { [weak self] window, _ in
            guard let self, !idle, let edit = edits.last,
                self.window?.windowScene?.lastPublicationMetrics.commits == 1
            else { return nil }
            if edits[edits.count - 1].published == nil {
                edits[edits.count - 1].published = DispatchTime.now().uptimeNanoseconds
            }
            return WindowFrameProbe { [history] id, event in
                guard id.window == window else { return }
                history.withLock {
                    $0.record(id, event, run: 1, effects: [edit.start])
                }
            }
        }
        start()
    }

    private func start() {
        movement = requestFrames { [weak self] _ in self?.advance() }
    }

    // Sample the process outside the edits. Keep the per-edit path free
    // of sampling, logging and queries to the host.
    private func processTime() -> UInt64? {
        var time = timespec()
        guard unsafe clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time) == 0 else { return nil }
        return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }

    private func mark(_ name: String) {
        let stamp = DispatchTime.now().uptimeNanoseconds
        FileHandle.standardOutput.write(Data("scene \(name) \(edits.count) \(stamp)\n".utf8))
    }

    private func peakResidentBytes() -> Int? {
        var usage = rusage()
        #if os(Linux)
        guard unsafe getrusage(Int32(RUSAGE_SELF.rawValue), &usage) == 0 else { return nil }
        return usage.ru_maxrss * 1024
        #else
        guard unsafe getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        return usage.ru_maxrss
        #endif
    }

    package override func layout() {
        let side = MutationList.extent
        list.frame = Rect(
            x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(),
            width: side, height: side)
    }

    private func advance() {
        frames += 1
        if frames == 1 {
            let first = "list first callback_ns=\(DispatchTime.now().uptimeNanoseconds)\n"
            FileHandle.standardOutput.write(Data(first.utf8))
        }
        if frames == 30 {
            let windowed = CommandLine.arguments.contains("--windowed")
            if returnAfterEntry || windowed { originalSize = bounds.size }
            if !windowed { window?.toggleFullScreen() }
        }
        settled = bounds.size == size ? settled + 1 : 0
        size = bounds.size
        guard frames > 90, settled > 60, let scene = window?.windowScene else { return }
        if returnAfterEntry {
            guard window?.isFullScreen == true else { return }
            returnAfterEntry = false
            settled = 0
            window?.toggleFullScreen()
            return
        }
        if let originalSize, window?.isFullScreen != false || bounds.size != originalSize { return }
        if warmup > 0 {
            // Give every variant the same warmup, including material and text changes.
            list.apply(Self.mixed[(18 - warmup) % Self.mixed.count])
            warmup -= 1
            if warmup == 0 {
                movement?.cancel()
                movement = nil
                FileHandle.standardOutput.write(Data("list ready\n".utf8))
            }
            return
        }
        // Observe the previous turn after the host has flushed it. Do no
        // traversals or formatting on the measured path.
        if idle {
            if let cpuStart, let end = processTime(), end >= cpuStart { cpuSpent = end - cpuStart }
            if !structural { mark("rests") }
            movement?.cancel()
            movement = nil
            WindowFrameProbe.capture = nil
            let clean = scene.lastPublicationMetrics.commits == 0 && list.work == .init()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                if variant == .scroll || variant == .single, let start = processTime() {
                    try? await Task.sleep(for: .seconds(1))
                    if let end = processTime(), end >= start { idleCPU = end - start }
                }
                report(clean: clean)
            }
            return
        }
        if !edits.isEmpty {
            edits[edits.count - 1].layout = list.work
            edits[edits.count - 1].publication = scene.lastPublicationMetrics
        }
        if edits.count == (structural ? 12 : variant.steps) {
            idle = true
            list.apply(.idle)
            return
        }
        let change: Change
        if variant == .scroll {
            change = edits.count.isMultiple(of: 30) ? .text : .move
        } else {
            change = changes[edits.count % changes.count]
        }
        edits.append(Edit(change: change, start: DispatchTime.now().uptimeNanoseconds))
        if variant == .scroll && !list.scroll(step: edits.count) { stayedVisible = false }
        list.apply(change)
    }

    private func report(clean: Bool) {
        if structural {
            let valid = clean && edits.allSatisfy { $0.publication.commits == 1 }
            FileHandle.standardOutput.write(Data("mutation structural valid=\(valid)\n".utf8))
            return
        }
        let history = history.withLock { $0 }
        let frames = history.samples.values.sorted { $0.id.serial < $1.id.serial }
        let presented = frames.filter { $0.shown != nil }
        let gaps = zip(frames, frames.dropFirst()).compactMap { $1.missed(since: $0) }
        let completed = frames.compactMap(\.completion)
        let source = completed.first
        let output = source?.output
        let dropped = frames.filter { if case .discarded = $0.feedback { true } else { false } }
        let untimed = frames.filter { if case .untimed = $0.feedback { true } else { false } }
        let pending = frames.filter { !$0.settled }
        let cancelled = frames.filter { if case .cancelled = $0.feedback { true } else { false } }
        let receipts = frames.filter { $0.completion?.source == .receipt }
        let retired = frames.filter { $0.retirement?.success == true }.count
        let byEdit = Dictionary(grouping: frames, by: { $0.effects.first })
        var lines: [String] = []
        let submittedCount = frames.filter { $0.end != nil }.count
        // This checks attribution and the fixture controls. The scaling and
        // timing gates compare the three reports outside the measured app.
        // A Mac gives the only frame after a rest no time.
        let lone = variant == .single && !frames.isEmpty && untimed.count == frames.count
        var valid =
            clean && history.lostEvents == 0 && (output != nil || lone) && pending.isEmpty
            && retired == submittedCount
            && frames.allSatisfy { $0.id.generation == frames.first?.id.generation }
            && completed.allSatisfy {
                $0.output == output && $0.source == source?.source && $0.refresh == source?.refresh
            }
        for change in changes {
            let group = edits.filter { $0.change == change }
            let attempts = group.flatMap { byEdit[$0.start] ?? [] }
            let work = attempts.compactMap(\.work)
            var latency: [UInt64] = []
            var toCallback: [UInt64] = []
            var toSubmit: [UInt64] = []
            var afterSubmit: [UInt64] = []
            var receipt: [UInt64] = []
            for edit in group {
                let attempts = byEdit[edit.start] ?? []
                valid = valid && attempts.contains { $0.revision != nil }
                if let first = attempts.first {
                    switch history.response(
                        window: first.id.window, effect: edit.start, occurred: edit.start)
                    {
                    case .shown(_, let time, _, _): latency.append(time)
                    case .receipt(_, let elapsed): receipt.append(elapsed)
                    case .untimed, .unknown, .noEffect: break
                    }
                }
                for sample in attempts {
                    if sample.end != nil && !Self.ordered(sample) { valid = false }
                    if let callback = sample.target?.callbackNanoseconds, callback >= edit.start {
                        toCallback.append(callback - edit.start)
                    }
                    if let end = sample.end, end >= edit.start { toSubmit.append(end - edit.start) }
                    if let end = sample.end, let shown = sample.shown, shown.time >= end {
                        afterSubmit.append(shown.time - end)
                    }
                    lines.append(Self.record(sample, edit: edit))
                }
                valid = valid && edit.publication.commits == 1
                switch change {
                case .text: valid = valid && edit.layout.changed == 0
                case .wrap: valid = valid && edit.layout.changed == variant.count
                case .move:
                    if variant != .scroll {
                        valid = valid && edit.layout == .init() && edit.publication.paintBytes == 0
                    }
                case .idle: break
                }
            }
            let submitted = attempts.filter { $0.end != nil }
            let revisions = Set(submitted.compactMap(\.revision))
            valid =
                valid && (!latency.isEmpty || !receipt.isEmpty || lone)
                && work.count == submitted.count
                && revisions.count == group.count
            valid = valid && work.allSatisfy { $0.targetPixels > 0 && $0.passes > 0 }
            if variant == .plain || variant == .motion {
                valid = valid && work.allSatisfy { $0.materialReadPixels == 0 }
            } else if change != .move {
                valid = valid && work.contains { $0.materialReadPixels > 0 }
            }
            if change == .move && variant != .scroll {
                valid = valid && work.allSatisfy { $0.painted == 0 }
            }
            var line = "edit \(change.rawValue) edits=\(group.count) attempts=\(attempts.count)"
            line += " revisions=\(revisions.count) shown=\(latency.count)"
            line += " latency_ns=\(Self.times(latency)) receipt_ns=\(Self.times(receipt))"
            // A Wayland target can still carry a callback from before idle.
            // Keep that timestamp in the raw observation, outside the active span.
            let active = attempts.filter {
                guard let resumed, let callback = $0.target?.callbackNanoseconds else {
                    return false
                }
                return callback >= resumed
            }
            line += " callback_to_submit_ns=\(Self.times(active.compactMap(\.duration)))"
            line += " active_callbacks=\(active.count)"
            let margins = submitted.compactMap(\.submissionMargin)
            let fractions = submitted.compactMap(\.submissionFraction)
            line += " deadlines=\(margins.count) late=\(margins.filter { $0 < 0 }.count)"
            line += " below_1ms=\(margins.filter { $0 < 1_000_000 }.count)"
            line += " window_count=\(fractions.count)"
            line += " window_used_bp=\(Self.times(fractions.map { ($0 * 10_000).rounded() }))"
            let spans = submitted.compactMap(\.retirement?.composition)
            line += " composition_count=\(spans.count)"
            line += " composition_gpu_ns=\(Self.times(spans.map { $0.upperBound - $0.lowerBound }))"
            line += " plan_ns=\(Self.times(work.map(\.planNs)))"
            line += " to_callback_ns=\(Self.times(toCallback)) callback_count=\(toCallback.count)"
            line += " to_submit_ns=\(Self.times(toSubmit))"
            line += " submit_to_shown_ns=\(Self.times(afterSubmit))"
            line += " measures=\(group.map(\.layout.measured).max() ?? 0)"
            line += " arranged=\(group.map(\.layout.arranged).max() ?? 0)"
            line += " frames=\(group.map(\.layout.changed).max() ?? 0)"
            line += " visits=\(group.map(\.publication.nodesVisited).max() ?? 0)"
            line += " snapshots=\(group.map(\.publication.snapshotsAuthored).max() ?? 0)"
            line += " translations=\(group.map(\.publication.translationsAuthored).max() ?? 0)"
            line += " paint_bytes=\(group.map(\.publication.paintBytes).max() ?? 0)"
            line +=
                " compiled=\(Self.pair(work.map(\.compiled))) planned=\(Self.pair(work.map(\.planned)))"
            line +=
                " drawn=\(Self.pair(work.map(\.drawn))) painted=\(Self.pair(work.map(\.painted)))"
            line +=
                " damage=\(Self.pair(work.map(\.damagePixels))) blur=\(Self.pair(work.map(\.backdropRegions)))"
            line += " reads=\(Self.pair(work.map(\.materialReadPixels)))"
            line +=
                " visited=\(Self.pair(work.map(\.visited))) lowered=\(Self.pair(work.map(\.lowered)))"
            line +=
                " copied=\(Self.pair(work.map(\.copied))) coverage=\(Self.pair(work.map(\.coverage)))"
            line +=
                " lookups=\(Self.pair(work.map(\.lookups))) compared=\(Self.pair(work.map(\.compared)))"
            line += " candidates=\(Self.pair(work.map(\.candidates)))"
            lines.append(line)
        }
        let misses = gaps.isEmpty ? "unknown" : String(gaps.reduce(0, +))
        var result = "mutation \(variant.rawValue) clean=\(clean) submissions=\(submittedCount)"
        result += " process_cpu_ns=\(cpuSpent.map(String.init) ?? "unknown")"
        if variant == .scroll || variant == .single {
            let peak = peakResidentBytes()
            valid = valid && stayedVisible && peak != nil && idleCPU != nil && resumed != nil
            func delay(_ time: UInt64?) -> String {
                guard let resumed, let time, time >= resumed else { return "unknown" }
                return String(time - resumed)
            }
            // A newer edit can be the first one shown. Never credit an
            // earlier edit with that time.
            let first = edits.first.flatMap { byEdit[$0.start] } ?? []
            result += " first_edit_ns=\(delay(first.compactMap { $0.shown?.time }.min()))"
            result += " first_frame_ns=\(delay(presented.compactMap { $0.shown?.time }.min()))"
            result += " visible=\(stayedVisible) resume_ns=\(resumed.map(String.init) ?? "unknown")"
            result += " peak_rss_bytes=\(peak.map(String.init) ?? "unknown")"
            result += " idle_cpu_ns=\(idleCPU.map(String.init) ?? "unknown")"
        }
        // The three edit kinds interleave. Measure delivery in submission
        // order across them all, independently of per-edit response time.
        let intervals = zip(presented, presented.dropFirst()).compactMap { first, second in
            second.presentationInterval(since: first)
        }
        result += " interval_ns=\(Self.times(intervals)) intervals=\(intervals.count)"
        result += " retired=\(retired) shown=\(presented.count) receipts=\(receipts.count)"
        result += " untimed=\(untimed.count) discarded=\(dropped.count)"
        result += " cancelled=\(cancelled.count)"
        result += " pending=\(pending.count) lost=\(history.lostEvents)"
        result += " missed=\(misses) gaps=\(gaps.count)/\(max(0, frames.count - 1))"
        if source?.source == .drawable, case .fixed(let period) = source?.refresh, period > 0 {
            result += Self.drawableTiming(frames, period: period)
        }
        result += " source=\(String(describing: source?.source)) output=\(output ?? 0)"
        result += " refresh=\(String(describing: source?.refresh)) valid=\(valid)"
        lines.append(result)
        FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    /// A drawable can arrive every refresh and stay one refresh behind.
    /// Compare each one to its own host target, in submission order, after
    /// recording stops. A gap in feedback breaks the run of late results.
    private static func drawableTiming(
        _ frames: [WindowFrameHistory.Sample], period: UInt64
    ) -> String {
        var starts: [Int64] = []
        var offsets: [Int64] = []
        var behind = 0
        var streak = 0
        var longest = 0
        for frame in frames {
            // GPU execution can begin before the submission call returns.
            if let gpu = frame.retirement?.composition?.lowerBound,
                let end = frame.end, let start = Int64(exactly: gpu),
                let submit = Int64(exactly: end)
            {
                starts.append(start - submit)
            }
            guard let shown = frame.shown, shown.source == .drawable,
                let target = frame.target, target.hostSupplied,
                let actual = Int64(exactly: shown.time),
                let predicted = Int64(exactly: target.presentationNanoseconds)
            else {
                streak = 0
                continue
            }
            let offset = actual - predicted
            offsets.append(offset)
            if offset > Int64(period / 2) {
                behind += 1
                streak += 1
                longest = max(longest, streak)
            } else {
                streak = 0
            }
        }
        return " gpu_starts=\(starts.count) gpu_start_minus_submit_ns=\(times(starts))"
            + " drawable_targets=\(offsets.count) drawable_minus_target_ns=\(times(offsets))"
            + " over_half_period=\(behind) longest_run=\(longest)"
    }

    private static func ordered(_ sample: WindowFrameHistory.Sample) -> Bool {
        guard let work = sample.work, let queued = work.queued,
            let received = work.received, let rendering = work.rendering,
            let reported = work.reported, let end = sample.end
        else { return false }
        return queued <= received && received <= rendering
            && rendering <= reported && reported <= end
    }

    /// Store the observations in the test log after measurement. A missing
    /// timestamp stays empty, including presentation on receipt-only hosts.
    private static func record(_ sample: WindowFrameHistory.Sample, edit: Edit) -> String {
        let values: [UInt64?] = [
            edit.start, sample.id.window, sample.id.generation, sample.id.serial, sample.revision,
            sample.target?.callbackNanoseconds, sample.end, sample.work?.planNs,
            sample.retirement?.time, sample.shown?.time, sample.completion?.sequence,
            sample.completion?.uncertainty,
        ]
        let data = values.map { $0.map(String.init) ?? "" }.joined(separator: ",")
        let outcome: String
        switch sample.feedback {
        case .received(let result): outcome = "\(result.source),\(result.time)"
        case .untimed: outcome = "untimed,"
        case .discarded: outcome = "discarded,"
        case .cancelled: outcome = "cancelled,"
        case .pending: outcome = "pending,"
        }
        let stages: [UInt64?] = [
            edit.published, sample.target?.deadlineNanoseconds,
            sample.target?.presentationNanoseconds, sample.renderer,
            sample.work?.damageNs, sample.work?.accumulatorNs, sample.work?.resolveNs,
            sample.work?.compositeNs, sample.work?.submitNs,
            sample.retirement?.composition?.lowerBound, sample.retirement?.composition?.upperBound,
            sample.work?.targetPixels, sample.work?.passes,
            sample.work.map { $0.directTarget ? 1 : 0 },
            sample.work?.queued, sample.work?.received,
            sample.work?.rendering, sample.work?.reported,
            sample.work?.acquireNs, sample.work?.recordNs, sample.work?.finalizeNs,
            sample.work?.renderThreadNs,
        ]
        let breakdown = stages.map { $0.map(String.init) ?? "" }.joined(separator: ",")
        return "observation \(edit.change.rawValue),\(data),\(outcome),\(breakdown)"
    }

    private static func times<T: Comparable>(_ values: [T]) -> String {
        let sorted = values.sorted()
        guard let maximum = sorted.last else { return "unknown" }
        func rank(_ p: Int) -> T { sorted[(p * sorted.count - 1) / 100] }
        return "\(rank(50))/\(rank(95))/\(rank(99))/\(maximum)"
    }

    private static func pair(_ values: [UInt64]) -> String {
        let sorted = values.sorted()
        if sorted.isEmpty { return "unknown" }
        return "\(sorted[(sorted.count - 1) / 2])/\(sorted[(99 * sorted.count - 1) / 100])"
    }
}
