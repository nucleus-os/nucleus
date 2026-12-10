import NucleusCompositorServer
import Testing

@testable import NucleusCompositorWaylandRuntime

/// Layout transactions: what a window-manager action records between two
/// latches applies at one latch, once every window it changes is ready.
@MainActor
@Suite struct WindowTransactionsTests {
    private static let timeout = WindowTransactions.clientTimeoutNs

    private func entry(
        _ windowID: WindowID, _ target: WindowRect, wait: WindowTransactions.Wait = .none,
        at nowNs: UInt64 = 0
    ) -> WindowTransactions.Entry {
        WindowTransactions.Entry(
            windowID: windowID, target: target, animated: true, wait: wait,
            deadlineNs: nowNs + Self.timeout, answered: nil)
    }

    @Test func aMoveAppliesAtTheNextLatch() {
        let transactions = WindowTransactions()
        let target = WindowRect(x: 960, y: 0, width: 960, height: 540)
        transactions.add(entry(1, target))
        let applied = transactions.latch(nowNs: 1)
        #expect(applied.map(\.frame) == [target])
        #expect(applied.first?.contentLanded == false)
        #expect(transactions.latch(nowNs: 2).isEmpty)
    }

    @Test func aResizeAppliesAtTheSizeItsClientChose() {
        let transactions = WindowTransactions()
        transactions.add(
            entry(1, WindowRect(x: 0, y: 0, width: 960, height: 1080), wait: .configure(serial: 7)))
        #expect(transactions.latch(nowNs: 1).isEmpty)
        // An older configure's answer does not answer this one.
        #expect(
            transactions.clientCommitted(
                1, ackedSerial: 6, x11Size: nil, frameSize: RenderSize(w: 400, h: 300)) == .none)
        #expect(transactions.latch(nowNs: 2).isEmpty)
        // The client chose a size of its own: the frame takes it at the target's origin.
        #expect(
            transactions.clientCommitted(
                1, ackedSerial: 7, x11Size: nil, frameSize: RenderSize(w: 900, h: 1000))
                == .answered)
        let applied = transactions.latch(nowNs: 3)
        #expect(applied.map(\.frame) == [WindowRect(x: 0, y: 0, width: 900, height: 1000)])
        #expect(applied.first?.contentLanded == true)
    }

    @Test func everyWindowOfATransactionAppliesAtOneLatch() {
        let transactions = WindowTransactions()
        transactions.add(entry(1, WindowRect(x: 960, y: 0, width: 960, height: 1080)))
        transactions.add(
            entry(2, WindowRect(x: 0, y: 0, width: 960, height: 1080), wait: .configure(serial: 3)))
        // The move is ready, the resize is not: neither applies.
        #expect(transactions.latch(nowNs: 1).isEmpty)
        _ = transactions.clientCommitted(
            2, ackedSerial: 3, x11Size: nil, frameSize: RenderSize(w: 960, h: 1080))
        #expect(transactions.latch(nowNs: 2).map(\.windowID) == [1, 2])
    }

    @Test func aClientThatMissesItsTimeoutLandsAtTheTargetAndBringsItsContentLater() {
        let transactions = WindowTransactions()
        let target = WindowRect(x: 0, y: 0, width: 960, height: 1080)
        transactions.add(entry(1, target, wait: .configure(serial: 4)))
        #expect(transactions.nextDeadlineNs == Self.timeout)
        #expect(transactions.latch(nowNs: Self.timeout - 1).isEmpty)
        let applied = transactions.latch(nowNs: Self.timeout)
        #expect(applied.map(\.frame) == [target])
        #expect(applied.first?.contentLanded == false)
        #expect(transactions.awaitsClient(1))
        #expect(
            transactions.clientCommitted(
                1, ackedSerial: 4, x11Size: nil, frameSize: RenderSize(w: 960, h: 1080))
                == .landedLate)
        #expect(!transactions.awaitsClient(1))
    }

    @Test func contentThatNeverComesIsAbandoned() {
        let transactions = WindowTransactions()
        transactions.add(
            entry(1, WindowRect(x: 0, y: 0, width: 960, height: 1080), wait: .configure(serial: 4)))
        _ = transactions.latch(nowNs: Self.timeout)
        let abandonAt = Self.timeout + WindowTransactions.lateContentNs
        #expect(transactions.nextDeadlineNs == abandonAt)
        #expect(transactions.takeAbandonedContent(nowNs: abandonAt - 1).isEmpty)
        #expect(transactions.takeAbandonedContent(nowNs: abandonAt) == [1])
        #expect(transactions.nextDeadlineNs == nil)
    }

    @Test func aNewerEntryReplacesTheWindowsOlderOne() {
        let transactions = WindowTransactions()
        transactions.add(
            entry(1, WindowRect(x: 0, y: 0, width: 960, height: 1080), wait: .configure(serial: 4)))
        _ = transactions.latch(nowNs: 1)
        let second = WindowRect(x: 960, y: 0, width: 960, height: 1080)
        transactions.add(entry(1, second, at: 2))
        // Only the newer target applies; the older configure's answer then
        // brings in content without its own frame.
        #expect(transactions.latch(nowNs: 3).map(\.frame) == [second])
        #expect(
            transactions.clientCommitted(
                1, ackedSerial: 4, x11Size: nil, frameSize: RenderSize(w: 960, h: 1080))
                == .landedLate)
    }

    @Test func anXwaylandResizeIsAnsweredByContentAtTheRequestedSize() {
        let transactions = WindowTransactions()
        transactions.add(
            entry(
                1, WindowRect(x: 0, y: 0, width: 960, height: 1108),
                wait: .x11(width: 960, height: 1080)))
        #expect(
            transactions.clientCommitted(
                1, ackedSerial: nil, x11Size: (400, 300), frameSize: RenderSize(w: 400, h: 328))
                == .none)
        #expect(
            transactions.clientCommitted(
                1, ackedSerial: nil, x11Size: (960, 1080), frameSize: RenderSize(w: 960, h: 1108))
                == .answered)
        #expect(transactions.latch(nowNs: 1).count == 1)
    }

    @Test func directManipulationCancelsTheWindowsEntry() {
        let transactions = WindowTransactions()
        transactions.add(
            entry(1, WindowRect(x: 0, y: 0, width: 960, height: 1080), wait: .configure(serial: 4)))
        transactions.cancel(1)
        #expect(!transactions.awaitsClient(1))
        #expect(transactions.latch(nowNs: Self.timeout).isEmpty)
        #expect(transactions.nextDeadlineNs == nil)
    }
}
