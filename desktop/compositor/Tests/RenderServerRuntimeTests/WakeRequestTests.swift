import Testing

@testable import RenderServerRuntime

/// Who keeps the display on, and what ends it.
@Suite struct WakeRequestTests {
    @Test func aRequestHoldsUntilItIsTakenBack() {
        var ledger = WakeRequestLedger()
        let film = ledger.hold(for: ":1.7")
        let call = ledger.hold(for: ":1.7")
        #expect(film != 0 && call != 0 && film != call)
        ledger.release(film, by: ":1.7")
        #expect(!ledger.isEmpty)
        ledger.release(call, by: ":1.7")
        #expect(ledger.isEmpty)
    }

    @Test func nobodyEndsTheRequestOfAnother() {
        var ledger = WakeRequestLedger()
        let film = ledger.hold(for: ":1.7")
        ledger.release(film, by: ":1.8")
        #expect(!ledger.isEmpty)
    }

    /// An application that crashes takes nothing back.
    @Test func requestsEndWithTheirApplication() {
        var ledger = WakeRequestLedger()
        _ = ledger.hold(for: ":1.7")
        _ = ledger.hold(for: ":1.7")
        let other = ledger.hold(for: ":1.70")
        ledger.releaseAll(of: ":1.7")
        #expect(!ledger.isEmpty)
        ledger.release(other, by: ":1.70")
        #expect(ledger.isEmpty)
    }
}
