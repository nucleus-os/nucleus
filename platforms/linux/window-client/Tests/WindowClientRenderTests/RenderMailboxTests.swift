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
