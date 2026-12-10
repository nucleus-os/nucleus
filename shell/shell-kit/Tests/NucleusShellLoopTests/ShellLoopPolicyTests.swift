import Glibc
import NucleusWindowClientProcessC
import Testing

@testable import NucleusWindowClientRuntime

@Suite struct ShellLoopPolicyTests {
    @Test func terminalFlagsDoNotRequireReadability() {
        for flag in [POLLHUP, POLLERR, POLLNVAL] {
            let result = NucleusWindowClientPollResult(revents: Int16(flag))
            #expect(result.isTerminal)
            #expect(!result.isReadable)
        }
    }

    @Test func closingASocketPeerProducesTerminalState() {
        var sockets: [Int32] = [-1, -1]
        let socketPairCreated =
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0
        #expect(socketPairCreated)
        defer { close(sockets[0]) }
        close(sockets[1])

        var descriptor = pollfd(
            fd: sockets[0],
            events: Int16(POLLIN),
            revents: 0)
        let terminalEventCount = unsafe poll(&descriptor, 1, 100)
        #expect(terminalEventCount == 1)
        #expect(NucleusWindowClientPollResult(revents: descriptor.revents).isTerminal)
    }

    @Test func idleHasAnInfiniteTimeout() {
        #expect(NucleusWindowClientDeadlineSet().pollTimeoutMilliseconds == -1)
    }

    @Test func zeroEventSourcesRemainDeadlineDriven() {
        #expect(
            !NucleusWindowClientPollInterestPolicy.shouldRegister(
                fileDescriptor: 70,
                events: 0))
        #expect(
            NucleusWindowClientPollInterestPolicy.shouldRegister(
                fileDescriptor: 70,
                events: Int16(POLLIN)))
        #expect(
            !NucleusWindowClientPollInterestPolicy.shouldRegister(
                fileDescriptor: -1,
                events: Int16(POLLIN)))
    }

    @Test func flushBackpressureAddsWriteInterestWithoutDisconnecting() {
        #expect(
            NucleusWindowClientFlushDisposition.classify(
                result: -1, error: EAGAIN) == .needsWrite)
        #expect(
            NucleusWindowClientFlushDisposition.classify(
                result: -1, error: EPIPE) == .disconnected(error: EPIPE))
        #expect(
            NucleusWindowClientFlushDisposition.classify(
                result: 0, error: EPIPE) == .flushed)
    }

    @Test func earliestDeadlineWinsAndRoundsUp() {
        var deadlines = NucleusWindowClientDeadlineSet()
        deadlines.add(relativeNanoseconds: 8_333_333)
        deadlines.add(relativeMicroseconds: 2_500)
        deadlines.add(relativeNanoseconds: 40_000_000)
        #expect(deadlines.earliestNanoseconds == 2_500_000)
        #expect(deadlines.pollTimeoutMilliseconds == 3)
    }

    @Test func rendererWakeWritesCoalesceIntoOnePollTurn() {
        let fd = nucleus_window_client_create_render_wake_fd()
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(nucleus_window_client_signal_render_wake(fd) != 0)
        #expect(nucleus_window_client_signal_render_wake(fd) != 0)
        #expect(nucleus_window_client_signal_render_wake(fd) != 0)

        var descriptor = pollfd(
            fd: fd, events: Int16(POLLIN), revents: 0)
        let signaledEventCount = unsafe poll(&descriptor, 1, 0)
        #expect(signaledEventCount == 1)
        #expect(nucleus_window_client_consume_render_wake(fd) == 1)
        descriptor.revents = 0
        let drainedEventCount = unsafe poll(&descriptor, 1, 0)
        #expect(drainedEventCount == 0)
    }
}
