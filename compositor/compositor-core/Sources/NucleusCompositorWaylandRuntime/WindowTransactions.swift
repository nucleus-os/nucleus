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
        let deadlineNs: UInt64
        /// The frame size the client chose, once it answered.
        var answered: RenderSize?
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

    /// Record `entry` in the open transaction. It replaces the window's entry
    /// in any older transaction; the replaced configure's answer then only
    /// brings in the content.
    func add(_ entry: Entry) {
        if let replaced = take(entry.windowID), replaced.wait != .none,
            replaced.answered == nil
        {
            awaitingContent[entry.windowID] = (replaced.wait, entry.deadlineNs)
        }
        open.entries[entry.windowID] = entry
    }

    /// Drop the window's entry and what it waits for: direct manipulation took
    /// the window, or it left the model.
    func cancel(_ windowID: WindowID) {
        _ = take(windowID)
        awaitingContent[windowID] = nil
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
            return .answered
        }
        for index in sealed.indices {
            guard var entry = sealed[index].entries[windowID], answers(entry.wait) else {
                continue
            }
            entry.wait = .none
            entry.answered = frameSize
            sealed[index].entries[windowID] = entry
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
        var applied: [Applied] = []
        sealed.removeAll { transaction in
            let ready = transaction.entries.values.allSatisfy {
                $0.wait == .none || nowNs >= $0.deadlineNs
            }
            guard ready else { return false }
            for entry in transaction.entries.values.sorted(by: { $0.windowID < $1.windowID }) {
                let answered = entry.answered
                if answered == nil, entry.wait != .none {
                    awaitingContent[entry.windowID] = (entry.wait, nowNs)
                }
                applied.append(
                    Applied(
                        windowID: entry.windowID,
                        frame: answered.map {
                            WindowRect(
                                x: entry.target.x, y: entry.target.y,
                                width: UInt32(max(1, $0.w.rounded(.up))),
                                height: UInt32(max(1, $0.h.rounded(.up))))
                        } ?? entry.target,
                        animated: entry.animated,
                        contentLanded: answered != nil))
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
            .filter { $0.wait != .none }.map(\.deadlineNs)
        let late = awaitingContent.values.map { $0.sinceNs + Self.lateContentNs }
        return (entries + late).min()
    }
}

extension RouterHost {
    /// Apply the layout transactions ready at `nowNs`, then publish the scene.
    /// A transaction still waiting keeps a wake armed for its timeout on every
    /// output, so the latch comes even when nothing else redraws.
    func latchScene(nowNs: UInt64) {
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
}
