import Glibc
import WaylandSocketC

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
    private var events = unsafe [epoll_event](repeating: epoll_event(), count: 128)
    private var signalled = false
    var descriptor: Int32 { poll.rawValue }

    init?() {
        poll = WaylandOwnedFileDescriptor(epoll_create1(Int32(EPOLL_CLOEXEC)))
        wake = WaylandOwnedFileDescriptor(eventfd(0, Int32(EFD_CLOEXEC | EFD_NONBLOCK)))
        guard descriptor >= 0, wake.rawValue >= 0,
            watch(wake.rawValue, token: 0)
        else { return nil }
    }

    func watch(
        _ fd: Int32, token: UInt64, modifying: Bool = false, write: Bool = false,
        hangupOnly: Bool = false
    ) -> Bool {
        var event = unsafe epoll_event()
        unsafe event.events = hangupOnly ? 0 : EPOLLIN.rawValue | (write ? EPOLLOUT.rawValue : 0)
        unsafe event.data.u64 = token
        let operation = modifying ? EPOLL_CTL_MOD : EPOLL_CTL_ADD
        return unsafe epoll_ctl(descriptor, operation, fd, &event) == 0
    }

    func remove(_ fd: Int32) {
        _ = epoll_ctl(descriptor, EPOLL_CTL_DEL, fd, nil)
    }

    func signal() throws(Failure) {
        guard !signalled else { return }
        while eventfd_write(wake.rawValue, 1) != 0 {
            if errno == EINTR { continue }
            if errno == EAGAIN { break }
            throw Failure(code: errno)
        }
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
                var value: eventfd_t = 0
                // The kernel initializes one eventfd_t synchronously. A
                // permanent error must not leave the queue marked awake.
                while unsafe eventfd_read(wake.rawValue, &value) != 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN { break }
                    throw Failure(code: errno)
                }
                signalled = false
                continue
            }
            let failed = unsafe event.events & (EPOLLERR.rawValue | EPOLLHUP.rawValue) != 0
            unsafe result.append(
                Ready(
                    token: token,
                    readable: failed || event.events & EPOLLIN.rawValue != 0,
                    writable: failed || event.events & EPOLLOUT.rawValue != 0))
        }
        return result
    }
}
