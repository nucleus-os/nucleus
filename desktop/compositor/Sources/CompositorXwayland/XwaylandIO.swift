import Dispatch
@unsafe import Glibc
@unsafe import CompositorXcbC
internal import BitmeadowSynchronization

package enum XwaylandObservation: Sendable {
    case queueDepth(Int)
    case setup(Duration)
    case command(Duration)
    case flush(Duration)
    case delivery(Duration)
}

/// XCB returns an independent malloc allocation. The worker transfers it
/// once to the event handler and never touches it again.
@safe final class XEvent: @unchecked Sendable {
    let raw: UnsafeMutablePointer<xcb_generic_event_t>
    init(_ raw: UnsafeMutablePointer<xcb_generic_event_t>) { unsafe self.raw = raw }
    deinit { unsafe free(raw) }
}

/// A single server generation. No actor state crosses into a command.
/// The reverse direction has one slot. The owner waits for an ack before
/// reading another event, so property reads and their application finish
/// before any later map, destruction or XID reuse is visible to policy.
private final class XChannel: Sendable {
    typealias Delivery = @MainActor @Sendable () -> Void
    typealias Command = @Sendable (XSession) -> Delivery?
    struct State {
        var commands: [Command] = []
        var result: Delivery?
        var awaiting = false
        var stopped = false
        var started: ContinuousClock.Instant?
    }

    let actor: Int32
    let worker: Int32
    private let interrupt: Int32
    private let state = Lock(State())

    private let observe: @Sendable (XwaylandObservation) -> Void

    init?(_ fd: Int32, observe: @escaping @Sendable (XwaylandObservation) -> Void) {
        self.observe = observe
        let interrupt = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard interrupt >= 0 else { return nil }
        var pair: [Int32] = [-1, -1]
        guard
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue | SOCK_NONBLOCK.rawValue | SOCK_CLOEXEC.rawValue),
                0, &pair) == 0
        else {
            close(interrupt)
            return nil
        }
        self.interrupt = interrupt
        actor = pair[0]
        worker = pair[1]
    }

    deinit {
        close(actor)
        close(worker)
        close(interrupt)
    }

    func stop() {
        state.withLock { $0.stopped = true }
        // The duplicate prevents interruption of a recycled descriptor.
        // Only the worker may disconnect XCB and close its original fd.
        _ = shutdown(interrupt, Int32(SHUT_RDWR))
        _ = shutdown(worker, Int32(SHUT_RDWR))
    }

    private func signal(_ fd: Int32) {
        var byte: UInt8 = 1
        while unsafe send(fd, &byte, 1, Int32(MSG_NOSIGNAL)) < 0 {
            if errno == EINTR { continue }
            if errno != EAGAIN { stop() }
            break
        }
    }

    private func drain(_ fd: Int32) {
        var bytes = [UInt8](repeating: 0, count: 256)
        while unsafe recv(fd, &bytes, bytes.count, 0) < 0 && errno == EINTR {}
    }

    func submit(_ command: @escaping Command) {
        let depth = state.withLock { state in
            guard !state.stopped, state.commands.count < 256 else { return 0 }
            state.commands.append(command)
            return state.commands.count
        }
        if depth == 0 { stop(); return }
        observe(.queueDepth(depth))
        if depth == 1 { signal(actor) }
    }

    @MainActor func dispatch() -> Bool {
        drain(actor)
        let (active, result) = state.withLock { (!$0.stopped, $0.result.take()) }
        guard active else { return false }
        if let result {
            let start = ContinuousClock.now
            result()
            observe(.delivery(start.duration(to: .now)))
            state.withLock { $0.awaiting = false }
            signal(actor)
        }
        return true
    }

    private func publish(_ delivery: @escaping Delivery) {
        state.withLock {
            precondition(!$0.awaiting)
            $0.awaiting = true
            $0.result = delivery
        }
        signal(worker)
    }

    func run(
        _ fd: Int32, ready: @escaping @MainActor @Sendable (XSetup) -> Void,
        event: @escaping @MainActor @Sendable (XEvent) -> Void
    ) {
        defer { stop() }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.setEventHandler { [weak self] in
            guard let self, let start = self.state.withLock({ $0.started }),
                start.duration(to: .now) >= .seconds(5)
            else { return }
            self.stop()
        }
        state.withLock { $0.started = .now }
        timer.schedule(deadline: .now() + 5)
        timer.resume()
        defer { timer.cancel() }
        let start = ContinuousClock.now
        guard let session = XSession(fd) else { return }
        observe(.setup(start.duration(to: .now)))
        let setup = session.setup
        publish { ready(setup) }
        while true {
            let (stopped, waiting, command) = state.withLock { state -> (Bool, Bool, Command?) in
                state.started = .now
                return (
                    state.stopped, state.awaiting,
                    state.awaiting || state.commands.isEmpty
                        ? nil : state.commands.removeFirst()
                )
            }
            if stopped { return }
            timer.schedule(deadline: .now() + 5)
            if let command {
                let begin = ContinuousClock.now
                let delivery = command(session)
                let flush = ContinuousClock.now
                observe(.command(begin.duration(to: flush)))
                guard unsafe xcb_flush(session.conn) > 0 else { return }
                observe(.flush(flush.duration(to: .now)))
                if let delivery { publish(delivery) }
                continue
            }
            if !waiting {
                if let raw = unsafe xcb_poll_for_event(session.conn) {
                    let packet = unsafe XEvent(raw)
                    publish { event(packet) }
                    continue
                }
                guard unsafe xcb_connection_has_error(session.conn) == 0 else { return }
            }
            state.withLock { $0.started = nil }
            timer.schedule(deadline: .distantFuture)
            var interests = [
                pollfd(fd: worker, events: Int16(POLLIN), revents: 0),
                pollfd(fd: waiting ? -1 : fd, events: Int16(POLLIN), revents: 0),
            ]
            if unsafe poll(&interests, 2, -1) < 0 {
                if errno == EINTR { continue }
                return
            }
            if interests[0].revents != 0 { drain(worker) }
        }
    }
}

@MainActor
final class XIO {
    private let channel: XChannel
    var descriptor: Int32 { channel.actor }
    init?(_ fd: Int32, observe: @escaping @Sendable (XwaylandObservation) -> Void = { _ in }) {
        guard let channel = XChannel(fd, observe: observe) else { close(fd); return nil }
        self.channel = channel
        // The first command is setup. Events cannot arrive before its ack.
        DispatchQueue(label: "cloud.bitmeadow.xwayland").async { [weak self] in
            channel.run(
                fd, ready: { [weak self] in self?.ready?($0) },
                event: { [weak self] in self?.event?($0) })
        }
    }

    var ready: ((XSetup) -> Void)?
    var event: ((XEvent) -> Void)?
    deinit { channel.stop() }
    func dispatch() -> Bool { channel.dispatch() }

    func write(_ body: @escaping @Sendable (OpaquePointer) -> Void) {
        channel.submit { session in
            unsafe body(session.conn); return nil
        }
    }

    func perform(_ body: @escaping @Sendable (XSession) -> Void) {
        channel.submit { session in
            body(session); return nil
        }
    }

    func request<Value: Sendable>(
        _ work: @escaping @Sendable (OpaquePointer) -> Value,
        then finish: @escaping @MainActor @Sendable (Value) -> Void
    ) {
        channel.submit { session in
            let result = unsafe work(session.conn)
            return { finish(result) }
        }
    }
}
