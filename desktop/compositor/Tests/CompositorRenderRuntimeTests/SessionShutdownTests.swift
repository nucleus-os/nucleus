import CompositorRendererLinux
import Testing

@testable import CompositorRenderRuntime

/// A session that ends waits for its display, but not for long: a display
/// that never answers leaves the rest to the closing device.
@Suite struct SessionShutdownTests {
    @Test func theSessionEndsWithTheDisplaysAnswer() {
        for (answer, disposition) in [
            (RendererRetirementResult.complete, SessionShutdown.Disposition.outputsDisabled),
            (.failed, .drmDeviceCloseRequired),
        ] {
            var shutdown = SessionShutdown(startedAtNanoseconds: 100, graceNanoseconds: 12)
            #expect(shutdown.disposition(atNanoseconds: 100) == nil)
            shutdown.displayAnswered(answer)
            #expect(shutdown.disposition(atNanoseconds: 101) == disposition)
            // The first answer stands, also after the limit.
            shutdown.displayAnswered(.complete)
            #expect(shutdown.disposition(atNanoseconds: 200) == disposition)
        }
    }

    @Test func aDisplayThatNeverAnswersHoldsTheSessionUpOnlyToTheLimit() {
        let shutdown = SessionShutdown(startedAtNanoseconds: 100, graceNanoseconds: 12)
        #expect(shutdown.deadlineNanoseconds == 112)
        #expect(shutdown.disposition(atNanoseconds: 111) == nil)
        #expect(shutdown.disposition(atNanoseconds: 112) == .drmDeviceCloseRequired)
    }
}
