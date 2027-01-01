import Foundation
import Glibc
import LinuxDBus
import BitmeadowSessionProtocol

/// A session environment that violates the session contract.
package struct SessionEnvironmentFailure: Error, CustomStringConvertible {
    package let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// The environment `nucomp session` constructs for everything it starts, as
/// the session contract defines it: a private runtime directory under the
/// login's `XDG_RUNTIME_DIR`, private XDG roots, the Wayland display the
/// compositor will own, and no inherited display, bus, or audio coordinates
/// except the login's PipeWire and PulseAudio sockets.
package struct SessionEnvironment {
    /// The session's private runtime directory, which is also its
    /// `XDG_RUNTIME_DIR`.
    package let runtimeDirectory: String
    /// The session's ID, which names its runtime directory and its cgroup.
    package let sessionID: String
    /// Whether the session created the runtime directory and removes it when
    /// the session ends. A runtime directory the caller supplied, as the
    /// systemd unit does, belongs to the caller.
    let ownsRuntimeDirectory: Bool

    /// Validate `environment`, the login's, create the session's directories,
    /// and export the session's variables into this process, whose children
    /// inherit them. Call before any thread starts.
    ///
    /// `executableDirectory`, which holds the session's own executables, is
    /// put first on `PATH`, so a client finds them even when the prefix is
    /// not on the login's `PATH`.
    ///
    /// `seat` is the udev seat the session runs on. logind manages only the
    /// seats it created, so on any other seat the compositor opens its devices
    /// through libseat's `noop` backend, which the seat's udev rules allow.
    package static func construct(
        _ environment: [String: String] = ProcessInfo.processInfo.environment,
        processID: pid_t = getpid(),
        executableDirectory: String,
        seat: String = SessionConfiguration.defaultSeat
    ) throws -> SessionEnvironment {
        let parentRuntime = trimmingTrailingSlashes(
            environment["XDG_RUNTIME_DIR"] ?? "/run/user/\(geteuid())")
        let home = trimmingTrailingSlashes(environment["HOME"] ?? "")
        guard parentRuntime.hasPrefix("/") else {
            throw SessionEnvironmentFailure(
                "XDG_RUNTIME_DIR must be an absolute path: \(parentRuntime)")
        }
        guard !["/", "/run", "/run/user"].contains(parentRuntime) else {
            throw SessionEnvironmentFailure("refusing unsafe XDG_RUNTIME_DIR: \(parentRuntime)")
        }
        switch kind(of: parentRuntime) {
        case .symbolicLink:
            throw SessionEnvironmentFailure("refusing symlink XDG_RUNTIME_DIR: \(parentRuntime)")
        case .directory:
            break
        case .missing, .other:
            throw SessionEnvironmentFailure(
                "XDG_RUNTIME_DIR must exist as a directory: \(parentRuntime)")
        }
        guard home.hasPrefix("/") else {
            throw SessionEnvironmentFailure("HOME must be an absolute path")
        }
        guard home != "/" else {
            throw SessionEnvironmentFailure("refusing unsafe HOME: \(home)")
        }

        var sessionID = environment["BITMEADOW_SESSION_ID"] ?? String(processID)
        guard !sessionID.isEmpty, !sessionID.contains("/") else {
            throw SessionEnvironmentFailure(
                "BITMEADOW_SESSION_ID must be non-empty and must not contain '/'")
        }
        let suppliedRuntime = environment["BITMEADOW_SESSION_RUNTIME_DIR"]
        let runtime = trimmingTrailingSlashes(
            suppliedRuntime ?? "\(parentRuntime)/bitmeadow-\(sessionID)")
        guard runtime.hasPrefix("/") else {
            throw SessionEnvironmentFailure("runtime dir must be an absolute path: \(runtime)")
        }
        let runtimeBase = String(runtime[runtime.index(after: runtime.lastIndex(of: "/")!)...])
        guard runtimeBase.hasPrefix("bitmeadow-"), runtimeBase.count > "bitmeadow-".count else {
            throw SessionEnvironmentFailure(
                "runtime dir basename must start with bitmeadow- and include an id: \(runtime)")
        }
        let runtimeSessionID = String(runtimeBase.dropFirst("bitmeadow-".count))
        if suppliedRuntime != nil {
            if environment["BITMEADOW_SESSION_ID"] == nil {
                sessionID = runtimeSessionID
            } else if sessionID != runtimeSessionID {
                throw SessionEnvironmentFailure(
                    "BITMEADOW_SESSION_ID must match BITMEADOW_SESSION_RUNTIME_DIR basename: "
                        + "\(sessionID) != \(runtimeSessionID)")
            }
        }
        guard parentDirectory(of: runtime) == parentRuntime else {
            throw SessionEnvironmentFailure(
                "runtime dir must be a direct child of XDG_RUNTIME_DIR: \(runtime)")
        }
        switch kind(of: runtime) {
        case .symbolicLink:
            throw SessionEnvironmentFailure("refusing symlink runtime dir: \(runtime)")
        case .other:
            throw SessionEnvironmentFailure(
                "runtime dir path exists but is not a directory: \(runtime)")
        case .missing where suppliedRuntime != nil:
            throw SessionEnvironmentFailure(
                "explicit runtime dir must already exist: \(runtime)")
        case .missing, .directory:
            break
        }

        let stateRoot = trimmingTrailingSlashes(
            environment["BITMEADOW_SESSION_STATE_ROOT"] ?? "\(home)/.config-bitmeadow")
        guard stateRoot.hasPrefix("/") else {
            throw SessionEnvironmentFailure("state root must be an absolute path: \(stateRoot)")
        }
        guard stateRoot != "/", stateRoot != home else {
            throw SessionEnvironmentFailure("refusing unsafe state root: \(stateRoot)")
        }
        switch kind(of: stateRoot) {
        case .symbolicLink:
            throw SessionEnvironmentFailure("refusing symlink state root: \(stateRoot)")
        case .other:
            throw SessionEnvironmentFailure(
                "state root path exists but is not a directory: \(stateRoot)")
        case .missing, .directory:
            break
        }

        // A runtime directory the session owns starts empty: a previous
        // session's sockets and portal state must not survive into this one.
        var ownsRuntime = false
        if suppliedRuntime == nil, kind(of: runtime) == .directory {
            try? FileManager.default.removeItem(atPath: runtime)
        }
        if kind(of: runtime) == .missing {
            guard unsafe mkdir(runtime, 0o700) == 0 else {
                throw SessionEnvironmentFailure(
                    "creating the runtime dir \(runtime) failed: errno \(errno)")
            }
            ownsRuntime = true
        }
        let session = SessionEnvironment(
            runtimeDirectory: runtime, sessionID: sessionID, ownsRuntimeDirectory: ownsRuntime)
        do {
            guard unsafe chmod(runtime, 0o700) == 0 else {
                throw SessionEnvironmentFailure(
                    "restricting the runtime dir \(runtime) failed: errno \(errno)")
            }
            let xdgRoot = environment["BITMEADOW_EPHEMERAL_CONFIG"] == "1" ? runtime : stateRoot
            try createXDGRoots(under: xdgRoot)

            var variables: [String: String?] = [
                "BITMEADOW_SESSION_ID": sessionID,
                "BITMEADOW_SESSION_RUNTIME_DIR": runtime,
                "XDG_RUNTIME_DIR": runtime,
                // The private runtime starts empty, so the compositor owns
                // this socket name; services the bus activates inherit it.
                "WAYLAND_DISPLAY": "wayland-0",
                "XDG_CONFIG_HOME": xdgRoot + "/config",
                "XDG_DATA_HOME": xdgRoot + "/data",
                "XDG_STATE_HOME": xdgRoot + "/state",
                "XDG_CACHE_HOME": xdgRoot + "/cache",
                "XDG_SESSION_TYPE": "wayland",
                "XDG_CURRENT_DESKTOP": "Bitmeadow:Wayland",
                "XDG_SESSION_DESKTOP": "Bitmeadow",
                "DESKTOP_SESSION": "Bitmeadow",
                "PATH": executableDirectory + (environment["PATH"].map { ":" + $0 } ?? ""),
                "XDG_SEAT": seat,
            ]
            if seat != SessionConfiguration.defaultSeat {
                variables["LIBSEAT_BACKEND"] = "noop"
            }
            for name in [
                "WAYLAND_SOCKET", "DISPLAY", "XAUTHORITY", "DBUS_SESSION_BUS_ADDRESS",
                "AT_SPI_BUS_ADDRESS", "DBUS_STARTER_ADDRESS", "DBUS_STARTER_BUS_TYPE",
                "PIPEWIRE_RUNTIME_DIR",
                "PIPEWIRE_REMOTE", "PULSE_SERVER",
            ] {
                variables[name] = .some(nil)
            }
            // The private XDG_CONFIG_HOME hides the user's Git identity, which
            // terminals and editors in the session still need.
            if environment["GIT_CONFIG_GLOBAL", default: ""].isEmpty {
                if isRegularFile("\(home)/.config/git/config") {
                    variables["GIT_CONFIG_GLOBAL"] = "\(home)/.config/git/config"
                } else if isRegularFile("\(home)/.gitconfig") {
                    variables["GIT_CONFIG_GLOBAL"] = "\(home)/.gitconfig"
                }
            }
            // Audio stays the login's: its sockets live in the login's runtime
            // directory, not the session's.
            if isSocket("\(parentRuntime)/pipewire-0") {
                variables["PIPEWIRE_RUNTIME_DIR"] = parentRuntime
                variables["PIPEWIRE_REMOTE"] = environment["PIPEWIRE_REMOTE"] ?? "pipewire-0"
            }
            if isSocket("\(parentRuntime)/pulse/native") {
                variables["PULSE_SERVER"] =
                    environment["PULSE_SERVER"] ?? "unix:\(parentRuntime)/pulse/native"
            }
            for (name, value) in variables {
                let result =
                    if let value { unsafe setenv(name, value, 1) } else { unsafe unsetenv(name) }
                guard result == 0 else {
                    throw SessionEnvironmentFailure("exporting \(name) failed: errno \(errno)")
                }
            }
        } catch {
            session.removeRuntimeDirectory()
            throw error
        }
        return session
    }

    /// Remove the runtime directory if the session created it. The document
    /// portal and GVfs each mount a FUSE file system there, which outlives a
    /// daemon that was killed and may still be unmounting as the bus exits,
    /// so detach them and retry briefly.
    package func removeRuntimeDirectory() {
        guard ownsRuntimeDirectory else { return }
        let mounts = ["doc", "gvfs"].map { "\(runtimeDirectory)/\($0)" }
        for _ in 0..<10 {
            // Never recursively delete through a file system still mounted.
            let detached = mounts.map(Self.detach).allSatisfy { $0 }
            if detached {
                try? FileManager.default.removeItem(atPath: runtimeDirectory)
                if kind(of: runtimeDirectory) == .missing { return }
            }
            usleep(50_000)
        }
    }

    /// Unmount the file system at `path`, if one is mounted there. Returns
    /// whether none remains.
    private static func detach(_ path: String) -> Bool {
        // A failed mount leaves an ordinary empty directory. rmdir removes it
        // without starting a helper or following a symlink. Linux reports
        // EBUSY for a mounted file system.
        guard unsafe rmdir(path) != 0, errno == EBUSY else { return true }
        let unmount = Process()
        unmount.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        unmount.arguments = ["fusermount3", "-u", "--", path]
        unmount.standardOutput = FileHandle.nullDevice
        unmount.standardError = FileHandle.nullDevice
        if (try? unmount.run()) != nil { unmount.waitUntilExit() }
        return unsafe rmdir(path) == 0 || errno != EBUSY
    }

    /// Check that `environment`, a client's that the session launched,
    /// matches the session contract, and that its session bus answers.
    @MainActor
    package static func validate(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        func fail(_ message: String) -> SessionEnvironmentFailure {
            SessionEnvironmentFailure(message)
        }
        func requireDirectory(_ name: String) throws -> String {
            guard let path = environment[name], !path.isEmpty else {
                throw fail("\(name) is not set")
            }
            guard path.hasPrefix("/") else { throw fail("\(name) must be absolute: \(path)") }
            switch kind(of: path) {
            case .symbolicLink: throw fail("\(name) must not be a symlink: \(path)")
            case .directory: return path
            case .missing, .other: throw fail("\(name) must be an existing directory: \(path)")
            }
        }

        let home = environment["HOME"] ?? ""
        guard home.hasPrefix("/") else { throw fail("HOME must be absolute") }
        guard home != "/" else { throw fail("HOME must not be /") }
        guard environment["XDG_SESSION_TYPE"] == "wayland" else {
            throw fail("XDG_SESSION_TYPE must be wayland")
        }
        let runtime = try requireDirectory("XDG_RUNTIME_DIR")
        let runtimeBase = String(runtime[runtime.index(after: runtime.lastIndex(of: "/")!)...])
        guard runtimeBase.hasPrefix("bitmeadow-"), runtimeBase.count > "bitmeadow-".count else {
            throw fail("XDG_RUNTIME_DIR basename must be bitmeadow-<id>: \(runtime)")
        }
        if let supplied = environment["BITMEADOW_SESSION_RUNTIME_DIR"], supplied != runtime {
            throw fail("BITMEADOW_SESSION_RUNTIME_DIR must match XDG_RUNTIME_DIR")
        }
        if let sessionID = environment["BITMEADOW_SESSION_ID"] {
            guard !sessionID.isEmpty else { throw fail("BITMEADOW_SESSION_ID must be non-empty") }
            guard !sessionID.contains("/") else {
                throw fail("BITMEADOW_SESSION_ID must not contain '/'")
            }
            guard "bitmeadow-" + sessionID == runtimeBase else {
                throw fail("BITMEADOW_SESSION_ID must match XDG_RUNTIME_DIR basename")
            }
        }

        guard let bus = environment["DBUS_SESSION_BUS_ADDRESS"], !bus.isEmpty else {
            throw fail("DBUS_SESSION_BUS_ADDRESS is not set")
        }
        guard bus == "unix:path=\(runtime)/bus" else {
            throw fail("DBUS_SESSION_BUS_ADDRESS is not the session's private bus: \(bus)")
        }
        guard environment["AT_SPI_BUS_ADDRESS"] == "unix:path=\(runtime)/at-spi-bus" else {
            throw fail(
                "AT_SPI_BUS_ADDRESS is not the session's accessibility bus: "
                    + (environment["AT_SPI_BUS_ADDRESS"] ?? "unset"))
        }

        guard let display = environment["WAYLAND_DISPLAY"], !display.isEmpty else {
            throw fail("WAYLAND_DISPLAY is not set")
        }
        let waylandSocket = display.hasPrefix("/") ? display : "\(runtime)/\(display)"
        guard isSocket(waylandSocket) else {
            throw fail("Wayland socket does not exist: \(waylandSocket)")
        }

        let config = try requireDirectory("XDG_CONFIG_HOME")
        let data = try requireDirectory("XDG_DATA_HOME")
        let state = try requireDirectory("XDG_STATE_HOME")
        let cache = try requireDirectory("XDG_CACHE_HOME")
        guard config.hasSuffix("/config") else {
            throw fail("XDG_CONFIG_HOME must be the XDG root's config: \(config)")
        }
        let xdgRoot = String(config.dropLast("/config".count))
        for (name, path, leaf) in [
            ("XDG_DATA_HOME", data, "data"), ("XDG_STATE_HOME", state, "state"),
            ("XDG_CACHE_HOME", cache, "cache"),
        ] where path != "\(xdgRoot)/\(leaf)" {
            throw fail("\(name) must share the XDG root: \(path)")
        }
        if environment["BITMEADOW_EPHEMERAL_CONFIG"] == "1" {
            guard xdgRoot == runtime else {
                throw fail("ephemeral XDG roots must live under XDG_RUNTIME_DIR")
            }
        } else if let stateRoot = environment["BITMEADOW_SESSION_STATE_ROOT"] {
            guard !stateRoot.isEmpty else {
                throw fail("BITMEADOW_SESSION_STATE_ROOT must be non-empty")
            }
            guard stateRoot.hasPrefix("/") else {
                throw fail("BITMEADOW_SESSION_STATE_ROOT must be absolute: \(stateRoot)")
            }
            guard stateRoot != "/" else { throw fail("BITMEADOW_SESSION_STATE_ROOT must not be /") }
            guard stateRoot != home else {
                throw fail("BITMEADOW_SESSION_STATE_ROOT must not equal HOME")
            }
            guard kind(of: stateRoot) != .symbolicLink else {
                throw fail("BITMEADOW_SESSION_STATE_ROOT must not be a symlink")
            }
            guard xdgRoot == stateRoot else {
                throw fail("XDG roots must live under BITMEADOW_SESSION_STATE_ROOT")
            }
        } else if xdgRoot != "\(home)/.config-bitmeadow" {
            throw fail("persistent XDG roots must live under HOME/.config-bitmeadow")
        }

        for name in [
            "WAYLAND_SOCKET", "DBUS_STARTER_ADDRESS", "DBUS_STARTER_BUS_TYPE", "XAUTHORITY",
        ]
        where environment[name] != nil {
            throw fail("\(name) must be unset for normal launched clients")
        }

        do {
            try DBusConnection(.session).call(
                service: "org.freedesktop.DBus", path: "/org/freedesktop/DBus",
                interface: "org.freedesktop.DBus", member: "ListNames")
        } catch {
            throw fail("session D-Bus did not answer ListNames: \(error)")
        }
    }

    private static func createXDGRoots(under root: String) throws {
        switch kind(of: root) {
        case .symbolicLink: throw SessionEnvironmentFailure("refusing symlink XDG root: \(root)")
        case .other:
            throw SessionEnvironmentFailure(
                "XDG root path exists but is not a directory: \(root)")
        case .missing, .directory: break
        }
        for leaf in ["config", "data", "state", "cache"] {
            let child = "\(root)/\(leaf)"
            try? FileManager.default.createDirectory(
                atPath: child, withIntermediateDirectories: true)
            switch kind(of: child) {
            case .symbolicLink:
                throw SessionEnvironmentFailure("refusing symlink XDG child root: \(child)")
            case .directory: break
            case .missing, .other:
                throw SessionEnvironmentFailure("XDG child root must be a directory: \(child)")
            }
        }
        for path in [root] + ["config", "data", "state", "cache"].map({ "\(root)/\($0)" }) {
            guard unsafe chmod(path, 0o700) == 0 else {
                throw SessionEnvironmentFailure("restricting \(path) failed: errno \(errno)")
            }
        }
    }
}

private enum FileKind {
    case missing, directory, symbolicLink, other
}

private func kind(of path: String) -> FileKind {
    var metadata = stat()
    guard unsafe lstat(path, &metadata) == 0 else { return .missing }
    switch metadata.st_mode & mode_t(S_IFMT) {
    case mode_t(S_IFDIR): return .directory
    case mode_t(S_IFLNK): return .symbolicLink
    default: return .other
    }
}

private func isRegularFile(_ path: String) -> Bool {
    var metadata = stat()
    return unsafe stat(path, &metadata) == 0
        && metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
}

private func isSocket(_ path: String) -> Bool {
    var metadata = stat()
    return unsafe stat(path, &metadata) == 0
        && metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK)
}

private func trimmingTrailingSlashes(_ path: String) -> String {
    var path = path
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
}

private func parentDirectory(of path: String) -> String {
    guard let separator = path.lastIndex(of: "/") else { return "" }
    return separator == path.startIndex ? "/" : String(path[..<separator])
}
