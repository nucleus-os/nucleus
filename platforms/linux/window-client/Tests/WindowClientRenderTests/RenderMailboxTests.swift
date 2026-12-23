#if os(Linux)
import NucleusRendering
import NucleusSynchronization
import Testing
@testable import WindowClientRender

private final class Wake: AsyncRenderWakeSink {
    func signalRenderWork() {}
}

@Test func renderDrainKeepsItsCreditAndCloseBypassesSaturation() {
    let losses = Lock(0)
    let mailbox = RenderMailbox(wake: Wake()) { reply in
        if case .lost = reply { losses.withLock { $0 += 1 } }
    }
    for _ in 0..<8192 { mailbox.send(.poll) }
    let first = mailbox.next()
    #expect(first?.count == 1)
    for id in 1...4095 { mailbox.send(.remove(UInt64(id))) }
    #expect(losses.withLock { $0 } == 0)
    mailbox.send(.remove(4096))
    mailbox.send(.remove(4097))
    #expect(losses.withLock { $0 } == 1)
    #expect(mailbox.next() == nil)
}

/// The renderer animates two surfaces while the UI is busy for 10,000 ticks.
@Test func aBusyUIFindsTheLatestReplyForEachSurface() {
    var replies = RenderReplies()
    var deliveries = 0
    for tick in 1...10_000 as ClosedRange<UInt64> {
        for id in 1...2 as ClosedRange<UInt64> {
            for reply in [RenderReply.idle(id), .posted(id, [:]), .settled(tick)]
            where replies.add(reply) { deliveries += 1 }
        }
        // Every buffer handed back is told.
        if tick % 1_000 == 0 { _ = replies.add(.released(tick)) }
    }
    #expect(deliveries == 1)
    let taken = replies.take()
    #expect(taken.clocks.count == 2 && taken.posted.count == 2)
    guard case .settled(10_000) = taken.settled else {
        Issue.record("not the latest revision: \(String(describing: taken.settled))")
        return
    }
    #expect(taken.retired == (1...10).map { $0 * 1_000 })
    #expect(replies.clocks.isEmpty && replies.retired.isEmpty)
    let again = replies.add(.idle(1))
    #expect(again, "the next reply schedules a delivery again")
}

@Test func reentrantRenderDemandSurvivesTheCurrentTurn() {
    let mailbox = RenderMailbox(wake: Wake()) { _ in }
    mailbox.send(.poll)
    let first = mailbox.next()
    #expect(first?.count == 1)
    mailbox.signalRenderWork()
    mailbox.signalRenderWork()
    let second = mailbox.next()
    #expect(second?.count == 1)
    mailbox.stop()
    #expect(mailbox.next() == nil)
}
#endif
