import Dispatch
import Glibc
import BitmeadowSynchronization
import WaylandSocketC
import Tracy

private let fileQueue = DispatchQueue(
    label: "cloud.bitmeadow.wayland-client-files", qos: .userInitiated, attributes: .concurrent)

/// One scheduler source per admitted read. The worker retains only this
/// mailbox, never the display or the receiver. Even after teardown a blocked
/// syscall keeps its reservation until the worker closes the input.
private final class FileMailbox<Value: Sendable>: Sendable {
    let descriptor: Int32
    let storage: WaylandCharge
    private let job: WaylandCharge
    private let right: WaylandCharge
    let result = Lock<Value?>(nil)
    let admitted = ContinuousClock.now
    let deadline = ContinuousClock.now + .seconds(5)

    init?(job: WaylandCharge, right: WaylandCharge, storage: WaylandCharge) {
        let timer = timerfd_create(CLOCK_MONOTONIC, Int32(TFD_CLOEXEC | TFD_NONBLOCK))
        guard timer >= 0 else { return nil }
        descriptor = timer
        self.job = job
        self.right = right
        self.storage = storage
        guard arm(seconds: 5) else { return nil }
    }

    // The timer wakes the reactor on either expiry or publication. Only
    // this mailbox closes it, after both the worker and reactor let go.
    func arm(seconds: Int) -> Bool {
        var spec = itimerspec()
        spec.it_value.tv_sec = seconds
        spec.it_value.tv_nsec = 1
        return unsafe timerfd_settime(descriptor, 0, &spec, nil) == 0
    }

    deinit { _ = close(descriptor) }
}

@MainActor
private final class FileJob<Value: Sendable>: WaylandScheduler.Source {
    let mailbox: FileMailbox<Value>
    let deliver: (Value?, WaylandCharge) -> Void
    var descriptor: Int32 { mailbox.descriptor }
    var wantsWrite: Bool { false }

    init(_ mailbox: FileMailbox<Value>, deliver: @escaping (Value?, WaylandCharge) -> Void) {
        self.mailbox = mailbox
        self.deliver = deliver
    }

    func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn)
        -> WaylandScheduler.Wait
    {
        let value = mailbox.result.withLock { $0 }
        if Trace.enabled {
            let elapsed = mailbox.admitted.duration(to: .now).components
            Trace.plot(
                "Wayland file to delivery (ns)",
                elapsed.seconds * 1_000_000_000 + elapsed.attoseconds / 1_000_000_000)
        }
        deliver(ContinuousClock.now < mailbox.deadline ? value : nil, mailbox.storage)
        return .closed
    }

    func removed() {}
}

extension WaylandRequest {
    /// Ordered jobs pause this connection's input only. Unordered clients
    /// must independently check target ownership on completion.
    package func readFile<Value: Sendable>(
        _ fd: consuming WaylandOwnedFileDescriptor, reserving bytes: Int, ordered: Bool = true,
        work: @escaping @Sendable (Int32) -> Value,
        finish:
            @escaping @MainActor (WaylandResourceHandle<Interface>, Value, WaylandCharge) -> Void
    ) -> Bool {
        let identity = key
        guard identity.isLive, let client = identity.connection,
            let job = WaylandCharge(client.accounts, .fileJobs),
            let storage = WaylandCharge(client.accounts, .fileBytes, bytes),
            let right = WaylandCharge(client.accounts, .rights),
            let mailbox = FileMailbox<Value>(job: job, right: right, storage: storage)
        else { return false }
        let source = FileJob(mailbox) { [weak client] value, storage in
            guard let client else { return }
            defer { if ordered { client.finishFile() } }
            guard identity.isLive, identity.connection === client, client.end == nil else { return }
            guard let value else {
                client.fail(.capacity)
                return
            }
            finish(WaylandResourceReference<Interface>(identity).handle, value, storage)
        }
        guard client.startFile(source, ordered: ordered) else { return false }
        let clientID = identity.client.opaqueValue
        let object = identity.id
        let raw = fd.take()
        fileQueue.async {
            if Trace.enabled {
                Trace.message("Wayland file client=\(clientID) object=\(object) reserve=\(bytes)")
            }
            let value = Trace.zone("Wayland file worker") { work(raw) }
            Trace.zone("Wayland file close") { _ = close(raw) }
            mailbox.result.withLock { $0 = .some(value) }
            _ = mailbox.arm(seconds: 0)
        }
        return true
    }
}
