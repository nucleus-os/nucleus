// Window-manager layout changes as transactions.
//
// A window-manager action that changes frames (tile, maximize, fullscreen,
// restore, a move to another space or output, a shell or foreign-toplevel
// request, a step of an interactive resize) records each window's new frame
// here. Everything recorded between two latches is one transaction. A window
// whose size changes waits for its client: its entry is ready when the client
// commits a buffer acknowledging the configure that asked for the size, or
// when the configure's timeout passes. A window whose size is unchanged is
// ready at once. At an output's latch every ready transaction applies, so the
// windows it changes change frame in the same scene publication.
//
// The steps of an interactive resize follow the client instead: each step
// waits for its answer with no timeout, so the window never shows content
// stretched off its size, and a commit answering an older step applies that
// step, so a client a configure behind the pointer still resizes with it.

internal import NucleusCompositorServer

@MainActor
final class WindowTransactions {
    /// How long a size change waits for its client before it lands anyway.
    static let clientTimeoutNs: UInt64 = 150_000_000
    /// How long a client that missed its timeout has to answer before the
    /// snapshot covering its content dissolves anyway.
    static let lateContentNs: UInt64 = 1_000_000_000

    /// What a window's entry waits for.
    enum Wait: Equatable {
        /// Nothing: the entry is ready.
        case none
        /// A commit acknowledging the configure with `serial`.
        case configure(serial: UInt32)
        /// An Xwayland commit at the requested content size.
        case x11(width: UInt32, height: UInt32)
    }

    struct Entry {
        let windowID: WindowID
        /// The frame the window manager asked for.
        let target: WindowRect
        /// Whether the window eases to its new frame.
        let animated: Bool
        var wait: Wait
        /// When the entry lands without its client; nil for a step of an
        /// interactive resize, which waits for its client.
        let deadlineNs: UInt64?
        /// The frame size the client chose, once it answered.
        var answered: RenderSize?
        /// The edges the target keeps where they are: a client that answers
        /// with a size of its own keeps them in place.
        var anchorsMaxX = false
        var anchorsMaxY = false

        /// The frame the entry lands at: the target, or the size the client
        /// chose against the target's anchored edges.
        var frame: WindowRect {
            guard let answered else { return target }
            let width = UInt32(max(1, answered.w.rounded(.up)))
            let height = UInt32(max(1, answered.h.rounded(.up)))
            return WindowRect(
                x: anchorsMaxX ? target.x + Double(target.width) - Double(width) : target.x,
                y: anchorsMaxY ? target.y + Double(target.height) - Double(height) : target.y,
                width: width, height: height)
        }
    }

    /// A window whose frame the latch changed.
    struct Applied {
        let windowID: WindowID
        let frame: WindowRect
        let animated: Bool
        /// Whether the client's content for the new frame has landed, so a
        /// snapshot covering the old content dissolves into it.
        let contentLanded: Bool
    }

    /// How a client's commit relates to the transactions.
    enum Answer: Equatable {
        /// The window has no transaction waiting on this commit.
        case none
        /// The commit answered the window's entry, which is now ready.
        case answered
        /// The commit answered a configure whose transaction already landed
        /// at its timeout: the content dissolves in now.
        case landedLate
    }

    private struct Transaction {
        var entries: [WindowID: Entry] = [:]
    }

    /// Transactions sealed at a latch, oldest first.
    private var sealed: [Transaction] = []
    /// What is recorded since the last latch.
    private var open = Transaction()
    /// Windows whose entry landed before their client answered, by what the
    /// answer must acknowledge and since when they wait.
    private var awaitingContent: [WindowID: (wait: Wait, sinceNs: UInt64)] = [:]
    /// Interactive-resize steps a newer step replaced before their client
    /// answered, oldest first.
    private var supersededSteps: [WindowID: [Entry]] = [:]
    /// Superseded steps their client answered, which land at the next latch.
    private var answeredSteps: [WindowID: Entry] = [:]

    /// Record `entry` in the open transaction. It replaces the window's entry
    /// in any older transaction; the replaced configure's answer then only
    /// brings in the content.
    func add(_ entry: Entry) {
        if let replaced = take(entry.windowID), replaced.wait != .none,
            replaced.answered == nil
        {
            if replaced.deadlineNs == nil {
                supersededSteps[entry.windowID, default: []].append(replaced)
            } else {
                awaitingContent[entry.windowID] = (
                    replaced.wait, entry.deadlineNs ?? replaced.deadlineNs ?? 0
                )
            }
        }
        open.entries[entry.windowID] = entry
    }

    /// Drop the window's entry and what it waits for: direct manipulation took
    /// the window, or it left the model.
    func cancel(_ windowID: WindowID) {
        _ = take(windowID)
        awaitingContent[windowID] = nil
        supersededSteps[windowID] = nil
        answeredSteps[windowID] = nil
    }

    func hasEntry(_ windowID: WindowID) -> Bool {
        open.entries[windowID] != nil || sealed.contains { $0.entries[windowID] != nil }
    }

    /// Whether the window has content to bring in: an entry or a landed
    /// transaction waiting on its client.
    func awaitsClient(_ windowID: WindowID) -> Bool {
        hasEntry(windowID) || awaitingContent[windowID] != nil
    }

    private func take(_ windowID: WindowID) -> Entry? {
        if let entry = open.entries.removeValue(forKey: windowID) { return entry }
        for index in sealed.indices {
            if let entry = sealed[index].entries.removeValue(forKey: windowID) {
                if sealed[index].entries.isEmpty { sealed.remove(at: index) }
                return entry
            }
        }
        return nil
    }

    /// A client committed a buffer acknowledging `ackedSerial` (xdg) or at
    /// `x11Size` (Xwayland), filling a frame of `frameSize`.
    func clientCommitted(
        _ windowID: WindowID, ackedSerial: UInt32?, x11Size: (UInt32, UInt32)?,
        frameSize: RenderSize
    ) -> Answer {
        func answers(_ wait: Wait) -> Bool {
            switch wait {
            case .none: false
            case .configure(let serial): ackedSerial.map { $0 >= serial } ?? false
            case .x11(let width, let height):
                x11Size.map { $0.0 == width && $0.1 == height } ?? false
            }
        }
        if let awaiting = awaitingContent[windowID], answers(awaiting.wait) {
            awaitingContent[windowID] = nil
            if !hasEntry(windowID) { return .landedLate }
        }
        if var entry = open.entries[windowID], answers(entry.wait) {
            entry.wait = .none
            entry.answered = frameSize
            open.entries[windowID] = entry
            supersededSteps[windowID] = nil
            answeredSteps[windowID] = nil
            return .answered
        }
        for index in sealed.indices {
            guard var entry = sealed[index].entries[windowID], answers(entry.wait) else {
                continue
            }
            entry.wait = .none
            entry.answered = frameSize
            sealed[index].entries[windowID] = entry
            supersededSteps[windowID] = nil
            answeredSteps[windowID] = nil
            return .answered
        }
        // A commit answering an older step of an interactive resize lands that
        // step; the newest keeps waiting.
        if let steps = supersededSteps[windowID],
            let index = steps.lastIndex(where: { answers($0.wait) })
        {
            var step = steps[index]
            step.wait = .none
            step.answered = frameSize
            answeredSteps[windowID] = step
            supersededSteps[windowID] = Array(steps[(index + 1)...])
            return .answered
        }
        return .none
    }

    /// The latch at `nowNs`: seal what was recorded since the last one, and
    /// apply every transaction whose entries are all ready, or past their
    /// timeout, oldest first.
    func latch(nowNs: UInt64) -> [Applied] {
        if !open.entries.isEmpty {
            sealed.append(open)
            open = Transaction()
        }
        var applied: [Applied] = answeredSteps.values.sorted { $0.windowID < $1.windowID }.map {
            Applied(windowID: $0.windowID, frame: $0.frame, animated: false, contentLanded: true)
        }
        answeredSteps.removeAll()
        sealed.removeAll { transaction in
            let ready = transaction.entries.values.allSatisfy { entry in
                entry.wait == .none || entry.deadlineNs.map { nowNs >= $0 } ?? false
            }
            guard ready else { return false }
            for entry in transaction.entries.values.sorted(by: { $0.windowID < $1.windowID }) {
                if entry.answered == nil, entry.wait != .none {
                    awaitingContent[entry.windowID] = (entry.wait, nowNs)
                }
                applied.append(
                    Applied(
                        windowID: entry.windowID, frame: entry.frame, animated: entry.animated,
                        contentLanded: entry.answered != nil))
            }
            return true
        }
        return applied
    }

    /// Windows whose client has not answered long after their transaction
    /// landed: their snapshot dissolves without the content.
    func takeAbandonedContent(nowNs: UInt64) -> [WindowID] {
        let abandoned = awaitingContent.filter { nowNs >= $0.value.sinceNs + Self.lateContentNs }
        for windowID in abandoned.keys { awaitingContent[windowID] = nil }
        return abandoned.keys.sorted()
    }

    /// The earliest time a waiting entry times out or abandoned content
    /// dissolves.
    var nextDeadlineNs: UInt64? {
        let entries = ([open] + sealed).flatMap(\.entries.values)
            .filter { $0.wait != .none }.compactMap(\.deadlineNs)
        let late = awaitingContent.values.map { $0.sinceNs + Self.lateContentNs }
        return (entries + late).min()
    }
}

extension RouterHost {
    /// Apply the content updates and layout transactions ready at `nowNs`,
    /// then publish the scene. `targets` holds the presentation each output
    /// composing now aims at. A transaction still waiting keeps a wake armed
    /// for its timeout on every output, so the latch comes even when nothing
    /// else redraws. Once the outputs have sampled the frame,
    /// `finishContentLatch` releases what the latch held.
    func latchScene(nowNs: UInt64, targets: [UInt64: UInt64]) {
        runtime?.compositor.latchContentUpdates(ContentLatch(nowNs: nowNs, targets: targets))
        for applied in transactions.latch(nowNs: nowNs) {
            guard let window = server.window(id: applied.windowID) else { continue }
            window.setFrame(applied.frame, motion: applied.animated ? .animated : .immediate)
            if applied.contentLanded { feeder?.contentLanded(window) }
        }
        for windowID in transactions.takeAbandonedContent(nowNs: nowNs) {
            if let window = server.window(id: windowID) { feeder?.contentLanded(window) }
        }
        if let deadline = transactions.nextDeadlineNs {
            for display in server.layout.displays { display.wake(atNanoseconds: deadline) }
        }
        feeder?.flush()
    }

    /// The outputs composing at the latch sampled their frames: the content
    /// they latched is active for the refresh, so its FIFO barriers clear,
    /// and the updates they held apply for the next frame.
    func finishContentLatch(nowNs: UInt64, targets: [UInt64: UInt64]) {
        runtime?.compositor.finishContentLatch(ContentLatch(nowNs: nowNs, targets: targets))
    }
}
