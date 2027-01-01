import Foundation
import Glibc
import BitmeadowSessionProtocol

/// The session's cgroup, `bitmeadow-session-<id>` under the delegated cgroup
/// the session started in, with a subtree for each role.
///
/// cgroup v2 keeps processes only in leaves of a subtree with controllers, so
/// the supervisor moves itself into the `supervisor` leaf and starts every
/// child into a leaf with `CLONE_INTO_CGROUP`. The session buses share the
/// `bus` leaf. The compositor and the shell are relaunched, so each start of
/// one gets a fresh leaf under its role's directory, `compositor/1`,
/// `compositor/2`, and so on. Ending a role kills its directory with
/// `cgroup.kill`, which reaches every process any start of the role launched
/// however it detached, waits for it to empty, and removes its leaves.
///
/// No child is ever started into a cgroup that was killed. Kernels carrying
/// the regression from "cgroup: fix race between fork and cgroup.kill",
/// fixed upstream by "cgroup: fix spurious SIGKILL of CLONE_INTO_CGROUP
/// children", kill at birth any child started into a cgroup whose kill count
/// differs from its parent's.
final class SessionCgroup {
    enum Leaf: String, CaseIterable {
        case supervisor
        case bus
        case compositor
        case shell

        init(_ role: SessionProcessRole) {
            switch role {
            case .compositor: self = .compositor
            case .shell: self = .shell
            case .supervisor: self = .supervisor
            }
        }
    }

    private static let mount = "/sys/fs/cgroup"
    /// How long a killed leaf may take to empty: the kernel delivers
    /// `SIGKILL` at once, and exiting processes release their memory.
    private static let emptyTimeoutMilliseconds: Int32 = 5_000

    /// The session cgroup's path in the cgroup hierarchy, as
    /// `/proc/<pid>/cgroup` names it.
    let path: String
    private let parentPath: String
    /// Descriptors of the leaves every start of a role shares: `supervisor`
    /// and `bus`.
    private var leafDescriptors: [Leaf: Int32] = [:]
    /// The last start's number in each relaunched role's directory.
    private var starts: [Leaf: Int] = [:]
    private var removed = false

    /// Whether every start of `leaf` gets a fresh leaf of its own.
    private static func startsFresh(_ leaf: Leaf) -> Bool {
        leaf == .compositor || leaf == .shell
    }

    /// The cgroup v2 path of this process; it fails on a hybrid or v1
    /// hierarchy, which a session cannot own a subtree of.
    static func current() throws -> String {
        guard let text = try? String(contentsOfFile: "/proc/self/cgroup", encoding: .utf8)
        else { throw SessionCgroupFailure("reading /proc/self/cgroup failed") }
        let lines = text.split(separator: "\n")
        guard lines.count == 1, lines[0].hasPrefix("0::/") else {
            throw SessionCgroupFailure(
                "the session needs a unified cgroup v2 hierarchy; /proc/self/cgroup reads \(text)")
        }
        return String(lines[0].dropFirst(3))
    }

    /// Create the session's cgroup and its leaves under `parentPath`, the
    /// delegated cgroup this process runs in, and move this process into
    /// `supervisor`.
    init(sessionID: String, under parentPath: String) throws {
        self.parentPath = parentPath
        path = (parentPath == "/" ? "" : parentPath) + "/bitmeadow-session-\(sessionID)"
        let root = Self.mount + path
        guard unsafe mkdir(root, 0o755) == 0 else {
            throw SessionCgroupFailure("creating the session cgroup \(root) failed: errno \(errno)")
        }
        do {
            for leaf in Leaf.allCases {
                let directory = root + "/" + leaf.rawValue
                guard unsafe mkdir(directory, 0o755) == 0 else {
                    throw SessionCgroupFailure("creating \(directory) failed: errno \(errno)")
                }
                guard !Self.startsFresh(leaf) else { continue }
                let descriptor = unsafe open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                guard descriptor >= 0 else {
                    throw SessionCgroupFailure("opening \(directory) failed: errno \(errno)")
                }
                leafDescriptors[leaf] = descriptor
            }
            try Self.write("0", to: root + "/supervisor/cgroup.procs")
        } catch {
            remove()
            throw error
        }
    }

    deinit {
        for descriptor in leafDescriptors.values { _ = close(descriptor) }
    }

    /// The directory descriptor of a leaf every start of `leaf` shares, which
    /// stays open as long as the session's cgroup.
    func descriptor(_ leaf: Leaf) -> Int32 {
        precondition(!Self.startsFresh(leaf), "\(leaf) starts into a fresh leaf")
        return leafDescriptors[leaf] ?? -1
    }

    /// Create a fresh leaf for one start of `leaf`, a relaunched role, and
    /// open it; the caller spawns the child into it and closes the
    /// descriptor.
    func startDescriptor(_ leaf: Leaf) throws -> Int32 {
        precondition(Self.startsFresh(leaf), "\(leaf) starts into its shared leaf")
        let start = (starts[leaf] ?? 0) + 1
        starts[leaf] = start
        let directory = Self.mount + path + "/" + leaf.rawValue + "/" + String(start)
        guard unsafe mkdir(directory, 0o755) == 0 else {
            throw SessionCgroupFailure("creating \(directory) failed: errno \(errno)")
        }
        let descriptor = unsafe open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw SessionCgroupFailure("opening \(directory) failed: errno \(errno)")
        }
        return descriptor
    }

    /// Kill every process in `leaf`, every start's for a relaunched role, and
    /// wait for it to empty; whether it did within the timeout. A relaunched
    /// role's emptied leaves are removed, so its next start gets a leaf no
    /// kill has touched.
    @discardableResult
    func kill(_ leaf: Leaf) -> Bool {
        let directory = Self.mount + path + "/" + leaf.rawValue
        // A leaf that no longer exists holds nothing.
        guard unsafe access(directory, F_OK) == 0 else { return true }
        guard (try? Self.write("1", to: directory + "/cgroup.kill")) != nil else {
            return false
        }
        guard Self.awaitEmpty(directory) else { return false }
        if Self.startsFresh(leaf) {
            for start in 1...max(starts[leaf] ?? 0, 1) {
                _ = unsafe rmdir(directory + "/" + String(start))
            }
        }
        return true
    }

    /// Kill every role, move this process back to the cgroup it started in,
    /// and remove the session's cgroup.
    func remove() {
        guard !removed else { return }
        removed = true
        let root = Self.mount + path
        for leaf in Leaf.allCases where leaf != .supervisor {
            kill(leaf)
        }
        try? Self.write("0", to: Self.mount + parentPath + "/cgroup.procs")
        for leaf in Leaf.allCases {
            for start in 1...max(starts[leaf] ?? 0, 1) where Self.startsFresh(leaf) {
                _ = unsafe rmdir(root + "/" + leaf.rawValue + "/" + String(start))
            }
            _ = unsafe rmdir(root + "/" + leaf.rawValue)
        }
        _ = unsafe rmdir(root)
    }

    private static func write(_ value: String, to file: String) throws {
        let descriptor = unsafe open(file, O_WRONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw SessionCgroupFailure("opening \(file) failed: errno \(errno)")
        }
        defer { _ = close(descriptor) }
        let bytes = Array(value.utf8)
        guard unsafe Glibc.write(descriptor, bytes, bytes.count) == bytes.count else {
            throw SessionCgroupFailure("writing \(file) failed: errno \(errno)")
        }
    }

    /// Wait for the cgroup `directory` to report no process in its subtree.
    /// `cgroup.events` raises `POLLPRI` whenever it changes.
    private static func awaitEmpty(_ directory: String) -> Bool {
        let descriptor = unsafe open(directory + "/cgroup.events", O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return errno == ENOENT }
        defer { _ = close(descriptor) }
        var remaining = emptyTimeoutMilliseconds
        while true {
            var buffer = [UInt8](repeating: 0, count: 256)
            let count = unsafe pread(descriptor, &buffer, buffer.count, 0)
            guard count > 0 else { return false }
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            if text.split(separator: "\n").contains("populated 0") { return true }
            guard remaining > 0 else { return false }
            let started = monotonicMilliseconds()
            var poll = pollfd(fd: descriptor, events: Int16(POLLPRI), revents: 0)
            _ = unsafe Glibc.poll(&poll, 1, remaining)
            remaining -= Int32(clamping: monotonicMilliseconds() - started)
        }
    }

    private static func monotonicMilliseconds() -> Int64 {
        var time = timespec(tv_sec: 0, tv_nsec: 0)
        unsafe clock_gettime(CLOCK_MONOTONIC, &time)
        return Int64(time.tv_sec) * 1_000 + Int64(time.tv_nsec) / 1_000_000
    }
}

struct SessionCgroupFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
