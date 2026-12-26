import CompositorInputC
import Dispatch
import Glibc
import Testing

@testable import CompositorInput

@MainActor
@Suite(.serialized)
struct SeatSessionOwnershipTests {
    @Test
    func inputClosesStayBoundedAndDrainBeforeHandoff() throws {
        func channel() throws -> (reader: Int32, writer: Int32) {
            var pair = [Int32](repeating: -1, count: 2)
            try #require(unsafe pipe(&pair) == 0)
            return (pair[0], pair[1])
        }
        func closed(_ fd: Int32) -> Bool {
            var probe = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            return unsafe poll(&probe, 1, 0) == 1 && probe.revents & Int16(POLLHUP) != 0
        }
        let first = try channel()
        let overflow = try channel()
        let next = try channel()
        defer {
            close(first.reader)
            close(overflow.reader)
            close(next.reader)
        }
        let queue = DispatchQueue(label: "test.input.close")
        let retirement = InputDescriptorRetirement(queue: queue, limit: 1)
        queue.suspend()
        retirement.retire(first.writer)
        retirement.retire(overflow.writer)
        #expect(!closed(first.reader))
        #expect(closed(overflow.reader))
        queue.resume()
        retirement.drain()
        #expect(closed(first.reader))
        queue.suspend()
        retirement.retire(next.writer)
        #expect(!closed(next.reader))
        queue.resume()
        retirement.drain()
        #expect(closed(next.reader))
    }

    @Test
    func failedNativeOpenReleasesListenerExactlyOnce() {
        for _ in 0..<256 {
            let session = unsafe SeatSession.open(
                using: .init(
                    open: { _, _ in nil },
                    close: { _ in
                        Issue.record("failed open attempted close")
                        return 0
                    },
                    disable: { _ in
                        Issue.record("failed open attempted disable")
                        return 0
                    }))
            #expect(session == nil)
        }
    }

    @Test
    func deferredDisableIsAcknowledgedExactlyOnceAndClosesExactlyOnce() {
        let fakeHandle = unsafe OpaquePointer(bitPattern: 1)!
        var listener: libseat_seat_listener?
        var userdata: UnsafeMutableRawPointer?
        var disableCalls = 0
        var closeCalls = 0
        var session: SeatSession? = unsafe SeatSession.open(
            using: .init(
                open: {
                    unsafe listener = $0?.pointee
                    unsafe userdata = $1
                    return unsafe fakeHandle
                },
                close: { handle in
                    #expect(unsafe handle == fakeHandle)
                    closeCalls += 1
                    return 0
                },
                disable: { handle in
                    #expect(unsafe handle == fakeHandle)
                    disableCalls += 1
                    return 0
                }))
        #expect(session != nil)
        session?.onDisable = { false }

        unsafe listener?.disable_seat?(fakeHandle, userdata)
        #expect(disableCalls == 0)
        session?.completeDisableAcknowledgement()
        session?.completeDisableAcknowledgement()
        #expect(disableCalls == 1)

        // A repeated libseat request is a new obligation, while repeated
        // completion attempts for one request remain inert.
        unsafe listener?.disable_seat?(fakeHandle, userdata)
        session?.completeDisableAcknowledgement()
        session?.completeDisableAcknowledgement()
        #expect(disableCalls == 2)
        session = nil
        #expect(closeCalls == 1)
    }
}
