import CompositorServer
import Testing

@testable import CompositorRenderRuntime

/// A blocked output becomes ready once, after its reply, whichever of the two
/// was known first.
@Suite struct OutputReadinessTests {
    private let first = FrameRequestID(serial: 1)
    private let second = FrameRequestID(serial: 2)

    @Test func anOutputTurnsReadyAfterTheReplyThatBlockedIt() {
        var readiness = OutputReadiness()
        readiness.ask(first, of: 7, generation: 3)
        #expect(readiness.reply(to: first, of: 7, blocked: true) == nil)
        #expect(readiness.ready(7, generation: 2) == nil, "an earlier binding's")
        #expect(readiness.ready(8, generation: 3) == nil, "another output's")
        #expect(readiness.ready(7, generation: 3) == first)
        #expect(readiness.ready(7, generation: 3) == nil)
    }

    @Test func whatTurnsReadyBeforeTheReplyIsKeptForIt() {
        var readiness = OutputReadiness()
        readiness.ask(first, of: 7, generation: 3)
        #expect(readiness.ready(7, generation: 3) == nil, "the reply is still to come")
        #expect(readiness.reply(to: first, of: 7, blocked: true) == first)
        #expect(readiness.ready(7, generation: 3) == nil)

        // It says nothing about the request after it.
        readiness.ask(second, of: 7, generation: 3)
        #expect(readiness.reply(to: second, of: 7, blocked: true) == nil)
        #expect(readiness.ready(7, generation: 3) == second)
    }

    @Test func aRequestThatWasTakenWaitsForNothing() {
        var readiness = OutputReadiness()
        readiness.ask(first, of: 7, generation: 3)
        #expect(readiness.ready(7, generation: 3) == nil)
        #expect(readiness.reply(to: first, of: 7, blocked: false) == nil)
        #expect(readiness.ready(7, generation: 3) == nil)
    }

    /// The output took a request for its new binding while the old one's was
    /// drawn.
    @Test func aLateReplySaysNothingOfTheRequestThatReplacedIt() {
        var readiness = OutputReadiness()
        readiness.ask(first, of: 7, generation: 3)
        readiness.forget(7)
        #expect(readiness.ready(7, generation: 3) == nil)
        readiness.ask(second, of: 7, generation: 4)
        #expect(readiness.ready(7, generation: 4) == nil)
        #expect(readiness.reply(to: first, of: 7, blocked: true) == nil)
        #expect(readiness.reply(to: second, of: 7, blocked: true) == second)
    }
}
