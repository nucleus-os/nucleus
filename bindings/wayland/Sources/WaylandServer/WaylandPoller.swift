import Glibc
import WaylandSocketC

/// Both eventfds use nonblocking counters. The syscall boundary returns
/// errno immediately, before another operation can change it.
struct WaylandCounter: Sendable {
    var write: @Sendable (Int32) -> Int32 = { eventfd_write($0, 1) == 0 ? 0 : errno }
    var read: @Sendable (Int32) -> Int32 = { fd in
        // The kernel initializes one eventfd_t during this call only.
        var value: eventfd_t = 0
        return unsafe eventfd_read(fd, &value) == 0 ? 0 : errno
    }

    func signal(_ fd: Int32) throws(WaylandPoller.Failure) { try perform(write, on: fd) }
    func drain(_ fd: Int32) throws(WaylandPoller.Failure) { try perform(read, on: fd) }

    // EAGAIN means the requested state already holds (readable on a
    // saturated write, drained on a read after a budgeted turn).
    private func perform(_ operation: @Sendable (Int32) -> Int32, on fd: Int32)
        throws(WaylandPoller.Failure)
    {
        while true {
            let code = operation(fd)
            if code == EINTR { continue }
            guard code == 0 || code == EAGAIN else { throw WaylandPoller.Failure(code: code) }
            return
        }
    }
}

/// Tokens are monotonic connection or listener identities. Token zero
/// belongs to the userspace ready queue. Descriptors are never tokens.
@MainActor
@safe final class WaylandPoller {
    struct Failure: Error { let code: Int32 }
    struct Ready {
        let token: UInt64
        let readable: Bool
        let writable: Bool
    }

    private let poll: WaylandOwnedFileDescriptor
    private let wake: WaylandOwnedFileDescriptor
    private let counter: WaylandCounter
    private var events = unsafe [epoll_event](repeating: epoll_event(), count: 128)
    private var signalled = false
    var descriptor: Int32 { poll.rawValue }

    init?(counter: WaylandCounter) {
        self.counter = counter
        poll = WaylandOwnedFileDescriptor(epoll_create1(Int32(EPOLL_CLOEXEC)))
        wake = WaylandOwnedFileDescriptor(eventfd(0, Int32(EFD_CLOEXEC | EFD_NONBLOCK)))
        guard descriptor >= 0, wake.rawValue >= 0,
            watch(wake.rawValue, token: 0)
        else { return nil }
    }

    func watch(
        _ fd: Int32, token: UInt64, modifying: Bool = false, write: Bool = false,
        hangupOnly: Bool = false, paused: Bool = false
    ) -> Bool {
        var event = unsafe epoll_event()
        let input = paused ? EPOLLRDHUP.rawValue : EPOLLIN.rawValue
        unsafe event.events = hangupOnly ? 0 : input | (write ? EPOLLOUT.rawValue : 0)
        unsafe event.data.u64 = token
        let operation = modifying ? EPOLL_CTL_MOD : EPOLL_CTL_ADD
        return unsafe epoll_ctl(descriptor, operation, fd, &event) == 0
    }

    func remove(_ fd: Int32) {
        _ = epoll_ctl(descriptor, EPOLL_CTL_DEL, fd, nil)
    }

    func signal() throws(Failure) {
        guard !signalled else { return }
        try counter.signal(wake.rawValue)
        signalled = true
    }

    func ready() throws(Failure) -> [Ready] {
        let maximum = unsafe Int32(events.count)
        let count = unsafe epoll_wait(descriptor, &events, maximum, 0)
        if count < 0 {
            if errno == EINTR { return [] }
            throw Failure(code: errno)
        }
        var result: [Ready] = []
        for i in 0..<Int(count) {
            let event = unsafe events[i]
            let token = unsafe event.data.u64
            if token == 0 {
                signalled = false
                try counter.drain(wake.rawValue)
                continue
            }
            let failed =
                unsafe event.events
                & (EPOLLERR.rawValue | EPOLLHUP.rawValue | EPOLLRDHUP.rawValue) != 0
            unsafe result.append(
                Ready(
                    token: token,
                    readable: failed || event.events & EPOLLIN.rawValue != 0,
                    writable: failed || event.events & EPOLLOUT.rawValue != 0))
        }
        return result
    }
}
