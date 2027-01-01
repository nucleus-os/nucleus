#if os(Linux)
import Glibc
import BitmeadowSynchronization
import WaylandClientC

/// The private actor has exactly one entry job. It runs the reactor to
/// completion on a dedicated pthread, outside the cooperative pool.
private final class ConnectionExecutor: SerialExecutor {
    private let started = Lock(false)
    let startupError = Lock<Int32>(0)
    private final class Entry: Sendable {
        let job: UnownedJob
        let executor: ConnectionExecutor
        init(_ job: UnownedJob, _ executor: ConnectionExecutor) {
            self.job = job
            self.executor = executor
        }
    }

    func enqueue(_ job: consuming ExecutorJob) {
        started.withLock {
            precondition(!$0)
            $0 = true
        }
        let entry = Entry(UnownedJob(job), self)
        let retained = unsafe Unmanaged.passRetained(entry)
        var thread = pthread_t()
        let result = unsafe pthread_create(
            &thread, nil,
            { data in
                let entry = unsafe Unmanaged<Entry>.fromOpaque(data!).takeRetainedValue()
                unsafe entry.job.runSynchronously(on: entry.executor.asUnownedSerialExecutor())
                return nil
            }, retained.toOpaque())
        if result != 0 {
            // Complete the one job with an error. No reactor or native
            // resource may start on the submitting executor.
            unsafe retained.release()
            startupError.withLock { $0 = result }
            unsafe entry.job.runSynchronously(on: asUnownedSerialExecutor())
            return
        }
        pthread_detach(thread)
    }
}

actor ClientOwner {
    private nonisolated let executor = ConnectionExecutor()
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe executor.asUnownedSerialExecutor()
    }

    func run(
        _ channel: ClientChannel, _ route: ClientRoute, _ socket: String?, _ right: ClientRight?
    ) {
        preconditionIsolated()
        let error = executor.startupError.withLock { $0 }
        guard error == 0 else { channel.fail(error); return }
        let display: OpaquePointer?
        if let right {
            unsafe display = wl_display_connect_to_fd(right.take())
        } else if let socket {
            unsafe display = wl_display_connect(socket)
        } else {
            unsafe display = wl_display_connect(nil)
        }
        guard let display = unsafe display else { channel.fail(errno == 0 ? EIO : errno); return }
        let client = unsafe NativeClient(self, channel, display, route)
        client.run()
        client.disconnect()
    }
}

/// Userdata is borrowed by libwayland until the owner destroys the proxy.
@safe final class WaylandClientListenerContext {
    unowned let native: NativeClient
    let target: ClientRoute
    let pointer: OpaquePointer
    var registry: ClientRegistry?

    @unsafe init(_ native: NativeClient, _ target: ClientRoute, _ pointer: OpaquePointer) {
        self.native = native
        self.target = target
        unsafe self.pointer = pointer
    }

    @unsafe static func recover(_ data: UnsafeMutableRawPointer) -> WaylandClientListenerContext {
        let context = unsafe Unmanaged<WaylandClientListenerContext>.fromOpaque(data)
            .takeUnretainedValue()
        context.native.checkOwner()
        return context
    }
}

/// Created, used and torn down entirely within ClientOwner.run.
@safe final class NativeClient {
    private let owner: ClientOwner
    private let thread = pthread_self()
    private let channel: ClientChannel
    private let display: OpaquePointer
    private let displayID: UInt
    // libwayland can deliver a null or retired object in an event after
    // local destruction. Never dereference userdata on an argument proxy.
    private var routes: [OpaquePointer: ClientRoute] = unsafe [:]
    private var proxies: [UInt: WaylandClientListenerContext] = [:]
    /// The `wl_pointer.frame` being read.
    var pointerFrame: [(event: WaylandInputEvent, delivery: Delivery)] = []

    @unsafe init(
        _ owner: ClientOwner, _ channel: ClientChannel, _ display: OpaquePointer,
        _ route: ClientRoute
    ) {
        self.owner = owner
        self.channel = channel
        unsafe self.display = display
        displayID = route.identity
    }

    func checkOwner() {
        owner.preconditionIsolated()
        precondition(pthread_equal(thread, pthread_self()) != 0)
    }

    @unsafe func proxy(_ key: UInt) throws(WaylandProxyError) -> OpaquePointer {
        checkOwner()
        if key == displayID { return unsafe display }
        guard let context = proxies[key] else { throw .destroyed }
        return unsafe context.pointer
    }

    @unsafe func proxy(_ key: UInt?) throws(WaylandProxyError) -> OpaquePointer? {
        guard let key else { return nil }
        return try unsafe proxy(key)
    }

    @unsafe func route(_ pointer: OpaquePointer?) -> ClientRoute? {
        checkOwner()
        guard let pointer = unsafe pointer else { return nil }
        return unsafe routes[pointer]
    }

    @unsafe func adopt<T: WaylandClientInterface>(
        _ pointer: OpaquePointer, _ route: ClientRoute, _: T.Type,
        subscriptions: [String: ClientSubscription]? = nil
    ) throws(WaylandProxyError) {
        checkOwner()
        let context = unsafe WaylandClientListenerContext(self, route, pointer)
        context.registry = subscriptions.map(ClientRegistry.init)
        unsafe routes[pointer] = route
        proxies[route.identity] = context
        let result = unsafe T.listen(pointer, Unmanaged.passUnretained(context).toOpaque())
        guard result == 0 else { throw .listenerInstallationFailed(result) }
        let id = unsafe wl_proxy_get_id(pointer)
        route.wireID.withLock { $0 = id }
    }

    @unsafe func child<T: WaylandClientInterface>(_ pointer: OpaquePointer, _ type: T.Type)
        -> ClientRoute?
    {
        let route = ClientRoute(version: unsafe wl_proxy_get_version(pointer))
        do { try unsafe adopt(pointer, route, type); return route } catch {
            channel.fail(EPROTO); return nil
        }
    }

    func rejectRegistry() { channel.fail(EPROTO) }

    func contains(_ key: UInt) -> Bool {
        checkOwner()
        return proxies[key] != nil
    }

    func forget(_ key: UInt) {
        checkOwner()
        if let context = proxies.removeValue(forKey: key) { unsafe routes[context.pointer] = nil }
    }

    func post(bytes: Int, rights: Int, _ event: @escaping Delivery) {
        checkOwner()
        if !channel.events.append(event, bytes: bytes, rights: rights) { channel.fail(ENOBUFS) }
    }

    func run() {
        checkOwner()
        let fd = unsafe wl_display_get_fd(display)
        while channel.error.withLock({ $0 == 0 }) {
            let stopping = channel.closing.withLock { $0 }
            do {
                try channel.requests.drain { batch in
                    for request in batch { try request(self) }
                }
            } catch {
                channel.fail(EPROTO)
                return
            }
            if channel.error.withLock({ $0 != 0 }) { return }
            while unsafe wl_display_prepare_read(display) != 0 {
                guard unsafe wl_display_dispatch_pending(display) >= 0 else { fail(); return }
            }
            var interest = Int16(POLLIN)
            if unsafe wl_display_flush(display) < 0 {
                guard errno == EAGAIN else {
                    unsafe wl_display_cancel_read(display)
                    fail()
                    return
                }
                interest |= Int16(POLLOUT)
            }
            if !stopping && channel.closing.withLock({ $0 }) {
                unsafe wl_display_cancel_read(display); continue
            }
            if stopping { unsafe wl_display_cancel_read(display); return }
            var sources = [
                pollfd(fd: fd, events: interest, revents: 0),
                pollfd(fd: channel.requests.fd, events: Int16(POLLIN), revents: 0),
            ]
            var ready: Int32
            repeat { ready = unsafe poll(&sources, 2, -1) } while ready < 0 && errno == EINTR
            if ready > 0 && sources[0].revents & Int16(POLLIN) != 0 {
                guard unsafe wl_display_read_events(display) >= 0,
                    unsafe wl_display_dispatch_pending(display) >= 0
                else { fail(); return }
            } else {
                unsafe wl_display_cancel_read(display)
                if ready < 0 || sources[0].revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                    fail()
                    return
                }
            }
        }
    }

    private func fail() {
        let code = unsafe wl_display_get_error(display)
        channel.fail(code == 0 ? EPIPE : code)
    }

    func disconnect() {
        checkOwner()
        for context in proxies.values { unsafe wl_proxy_destroy(context.pointer) }
        proxies.removeAll()
        unsafe routes.removeAll()
        unsafe wl_display_disconnect(display)
    }
}
#endif
