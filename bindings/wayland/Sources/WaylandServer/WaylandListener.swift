import Glibc
import WaylandSocketC

struct WaylandCredentials: Equatable {
    let pid: Int32
    let uid: UInt32
    let gid: UInt32

    init?(_ socket: Int32) {
        var peer = WaylandPeer()
        let flags = fcntl(socket, F_GETFL)
        guard flags >= 0, fcntl(socket, F_SETFD, FD_CLOEXEC) == 0,
            fcntl(socket, F_SETFL, flags | O_NONBLOCK) == 0,
            unsafe wayland_socket_peer(socket, &peer) == 0
        else { return nil }
        pid = peer.pid
        uid = peer.uid
        gid = peer.gid
    }
}

/// Filesystem socket binding has no bindat. Resolve the private, already
/// opened directory through procfs so replacements cannot redirect bind.
@MainActor
final class WaylandSocketPath {
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ value: stat) {
            device = value.st_dev
            inode = value.st_ino
        }
    }

    let name: String
    private let directory: WaylandOwnedFileDescriptor
    private let lock: WaylandOwnedFileDescriptor
    private let lockIdentity: Identity
    private var identity: Identity?

    private static func metadata(_ dir: Int32, _ name: String) -> stat? {
        var value = stat()
        guard unsafe fstatat(dir, name, &value, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return value
    }

    init?(runtime: String, name: String) {
        guard runtime.hasPrefix("/"), !runtime.utf8.contains(0),
            !name.isEmpty, name != ".", name != "..", !name.contains("/"),
            !name.utf8.contains(0),
            (runtime + "/" + name).utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        else { return nil }
        let dir = unsafe open(runtime, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        directory = WaylandOwnedFileDescriptor(dir)
        var value = stat()
        guard dir >= 0, unsafe fstat(dir, &value) == 0, value.st_uid == geteuid(),
            value.st_mode & 0o777 == 0o700
        else { return nil }
        let path = name + ".lock"
        let fd = unsafe openat(
            dir, path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))
        lock = WaylandOwnedFileDescriptor(fd)
        guard fd >= 0, unsafe fstat(fd, &value) == 0,
            value.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            value.st_uid == geteuid(), value.st_nlink == 1, wayland_socket_lock(fd) == 0,
            let current = Self.metadata(dir, path), Identity(current) == Identity(value)
        else { return nil }
        lockIdentity = Identity(value)
        self.name = name
    }

    private static func address(_ path: String, use: (UnsafePointer<sockaddr>, socklen_t) -> Int32)
        -> Bool
    {
        var address = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            for (index, byte) in path.utf8.enumerated() { unsafe destination[index] = byte }
        }
        return withUnsafePointer(to: &address) { pointer in
            unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe use($0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    private static func stream() -> Int32 {
        socket(
            AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue | SOCK_NONBLOCK.rawValue), 0
        )
    }

    func listen() -> WaylandOwnedFileDescriptor? {
        guard identity == nil else { return nil }
        let dir = directory.rawValue
        let path = "/proc/self/fd/\(dir)/\(name)"
        if let existing = Self.metadata(dir, name) {
            guard existing.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK),
                existing.st_uid == geteuid()
            else { return nil }
            let probe = WaylandOwnedFileDescriptor(Self.stream())
            guard probe.rawValue >= 0,
                unsafe !Self.address(path, use: { unsafe connect(probe.rawValue, $0, $1) }),
                errno == ECONNREFUSED, let current = Self.metadata(dir, name),
                Identity(current) == Identity(existing), unsafe unlinkat(dir, name, 0) == 0
            else { return nil }
        } else if errno != ENOENT {
            return nil
        }
        let result = WaylandOwnedFileDescriptor(Self.stream())
        guard result.rawValue >= 0,
            unsafe Self.address(path, use: { unsafe Glibc.bind(result.rawValue, $0, $1) }),
            let bound = Self.metadata(dir, name)
        else { return nil }
        identity = Identity(bound)
        guard Glibc.listen(result.rawValue, 128) == 0 else { return nil }
        return consume result
    }

    isolated deinit {
        let dir = directory.rawValue
        if let identity, let current = Self.metadata(dir, name), Identity(current) == identity {
            _ = unsafe unlinkat(dir, name, 0)
        }
        let path = name + ".lock"
        if let current = Self.metadata(dir, path), Identity(current) == lockIdentity {
            _ = unsafe unlinkat(dir, path, 0)
        }
    }
}

@MainActor
final class WaylandListener: WaylandScheduler.Source {
    typealias Admit = (consuming WaylandOwnedFileDescriptor) -> Void
    private var socket: WaylandOwnedFileDescriptor?
    private var path: WaylandSocketPath?
    private let admit: Admit
    private var revocation: Revocation?
    private weak var scheduler: WaylandScheduler?
    private var token: UInt64?
    private let accounts: WaylandAccounts?
    var descriptor: Int32 { socket?.rawValue ?? -1 }
    var wantsWrite: Bool { false }
    var name: String? { path?.name }

    static func named(
        _ name: String?, runtime: String, scheduler: WaylandScheduler,
        admit: @escaping Admit
    ) -> WaylandListener? {
        for index in 0..<(name == nil ? 32 : 1) {
            let candidate = name ?? "wayland-\(index)"
            guard let path = WaylandSocketPath(runtime: runtime, name: candidate),
                let socket = path.listen()
            else { continue }
            return WaylandListener(socket: socket, scheduler: scheduler, path: path, admit: admit)
        }
        return nil
    }

    init?(
        socket: consuming WaylandOwnedFileDescriptor, scheduler: WaylandScheduler,
        path: WaylandSocketPath? = nil, accounts: WaylandAccounts? = nil,
        admit: @escaping Admit
    ) {
        let fd = socket.rawValue
        let flags = fcntl(fd, F_GETFL)
        var listening: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
            fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
            unsafe getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &listening, &length) == 0,
            listening != 0, accounts?.reserve(.listeners) ?? true
        else { return nil }
        self.socket = consume socket
        self.path = path
        self.accounts = accounts
        self.scheduler = scheduler
        self.admit = admit
        guard let token = scheduler.add(self) else {
            accounts?.release(.listeners)
            return nil
        }
        self.token = token
    }

    /// The protocol signals hangup, not a readable byte. Watch only
    /// terminal events so buffered data neither spins nor masks shutdown.
    @MainActor
    private final class Revocation: WaylandScheduler.Source {
        weak var listener: WaylandListener?
        private var socket: WaylandOwnedFileDescriptor?
        var token: UInt64?
        var descriptor: Int32 { socket?.rawValue ?? -1 }
        var wantsWrite: Bool { false }

        init(_ socket: consuming WaylandOwnedFileDescriptor, listener: WaylandListener) {
            self.socket = consume socket
            self.listener = listener
        }

        var revoked: Bool {
            var interest = pollfd(fd: descriptor, events: 0, revents: 0)
            return unsafe poll(&interest, 1, 0) != 0
        }

        func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn)
            -> WaylandScheduler.Wait
        {
            listener?.stop()
            return .closed
        }

        func removed() {
            socket = nil
            token = nil
        }
    }

    func revokeOnHangup(_ fd: consuming WaylandOwnedFileDescriptor) -> Bool {
        guard let scheduler, token != nil, revocation == nil else { return false }
        let source = Revocation(fd, listener: self)
        guard let token = scheduler.add(source, hangupOnly: true) else {
            stop()
            return false
        }
        source.token = token
        revocation = source
        return true
    }

    func stop() {
        if let token { scheduler?.remove(token) }
    }

    func removed() {
        token = nil
        socket = nil
        path = nil
        if let token = revocation?.token { scheduler?.remove(token) }
        revocation = nil
        accounts?.release(.listeners)
    }

    func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn)
        -> WaylandScheduler.Wait
    {
        // Queue a listener denied its share ahead of the next epoll batch.
        guard turn.accepts > 0 else { return .runnable }
        while turn.accepts > 0 && !turn.expired {
            turn.operations -= 1
            // The hangup and listen events may be in either epoll order.
            if revocation?.revoked == true { return .closed }
            let result = wayland_socket_accept(descriptor)
            switch result {
            case 0...:
                turn.accepts -= 1
                let socket = WaylandOwnedFileDescriptor(result)
                if revocation?.revoked == true { return .closed }
                guard let scheduler else { return .closed }
                // The accepted socket is already counted by the kernel.
                scheduler.descriptors.refresh()
                guard scheduler.descriptors.credit(upTo: 1) > 0 else { continue }
                admit(socket)
                if token == nil { return .closed }
            case -EINTR, -ECONNABORTED: continue
            case -EAGAIN: return .input
            default: return .closed
            }
        }
        return .input
    }
}
