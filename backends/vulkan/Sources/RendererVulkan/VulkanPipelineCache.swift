#if os(Linux) || os(Android) || os(Windows)
import NucleusDiagnostics

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif os(Windows)
import WinSDK
#endif

/// Where a process keeps the renderer's Vulkan pipeline caches between runs:
/// one file per program and kind of GPU, which a later run's Graphite
/// context loads so it skips the compiles this run made. A program with no
/// cache its GPU's driver wrote starts from another program's, since every
/// program's warm-up compiles the same catalog. Identical GPUs, such as two
/// renderers' in one compositor, share the file: their driver compiles the
/// same pipelines, and each store replaces the file whole.
package struct VulkanPipelineCache: Sendable, Equatable {
    /// The directory holding the cache files; created on first use.
    package var directory: String

    package init(directory: String) {
        self.directory = directory
    }

    /// The user's cache directory: `$XDG_CACHE_HOME/nucleus/pipelines`, or
    /// `~/.cache/nucleus/pipelines` without it, and
    /// `%LOCALAPPDATA%/nucleus/pipelines` on Windows. Nil when no variable
    /// names the directory.
    package static func user() -> VulkanPipelineCache? {
        #if os(Windows)
        if let local = environment("LOCALAPPDATA") {
            return VulkanPipelineCache(directory: local + "/nucleus/pipelines")
        }
        return nil
        #else
        if let cache = environment("XDG_CACHE_HOME"), cache.hasPrefix("/") {
            return VulkanPipelineCache(directory: cache + "/nucleus/pipelines")
        }
        if let home = environment("HOME"), home.hasPrefix("/") {
            return VulkanPipelineCache(directory: home + "/.cache/nucleus/pipelines")
        }
        return nil
        #endif
    }

    /// The cache file for this program on `device`, after creating the
    /// directory; nil when the directory cannot be created. The driver
    /// discards a cache another driver version wrote, so the name carries
    /// only what selects the GPU.
    func path(for device: VulkanDeviceIdentity) -> String? {
        guard Self.makeDirectories(directory) else {
            NucleusLogger(subsystem: "vulkan-device").warning(
                "no pipeline cache: cannot create \(directory)")
            return nil
        }
        let program =
            CommandLine.arguments.first
            .flatMap { $0.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last }
            .map(String.init) ?? ""
        let name = program.isEmpty ? "renderer" : program
        return directory + "/" + name + Self.suffix(for: device)
    }

    /// The cache a new context on `device` loads: this program's own when
    /// the device's driver wrote it, otherwise the newest one that driver
    /// wrote for another program. Nil when the directory holds none the
    /// driver would load, as on a first run or after a driver update, until
    /// the first program's warm-up stores one.
    func source(for device: VulkanDeviceIdentity) -> String? {
        guard let own = path(for: device) else { return nil }
        if Self.modified(own, writtenBy: device) != nil { return own }
        #if os(Windows)
        let suffix = Self.suffix(for: device)
        var entry = WIN32_FIND_DATAW()
        let search = unsafe Self.wide(directory + "/*" + suffix) {
            unsafe FindFirstFileW($0, &entry)
        }
        guard let search = unsafe search, unsafe search != INVALID_HANDLE_VALUE else { return nil }
        defer { _ = unsafe FindClose(search) }
        var newest: (path: String, modified: UInt64)?
        repeat {
            let name = withUnsafeBytes(of: entry.cFileName) { bytes in
                let units = unsafe bytes.bindMemory(to: UInt16.self)
                return unsafe String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
            }
            let path = directory + "/" + name
            guard let modified = Self.modified(path, writtenBy: device),
                modified > newest?.modified ?? 0
            else { continue }
            newest = (path, modified)
        } while unsafe FindNextFileW(search, &entry)
        return newest?.path
        #else
        guard let entries = unsafe opendir(directory) else { return nil }
        defer { unsafe closedir(entries) }
        let suffix = Self.suffix(for: device)
        var newest: (path: String, modified: timespec)?
        while let entry = unsafe readdir(entries) {
            let name = unsafe withUnsafeBytes(of: entry.pointee.d_name) {
                unsafe String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
            }
            guard name.hasSuffix(suffix) else { continue }
            let path = directory + "/" + name
            guard let modified = Self.modified(path, writtenBy: device) else { continue }
            if let held = newest?.modified,
                (held.tv_sec, held.tv_nsec) >= (modified.tv_sec, modified.tv_nsec)
            {
                continue
            }
            newest = (path, modified)
        }
        return newest?.path
        #endif
    }

    /// What ends the name of every program's cache for `device`.
    private static func suffix(for device: VulkanDeviceIdentity) -> String {
        "-" + hex(device.vendorID) + "-" + hex(device.deviceID) + ".vkpipelines"
    }

    /// When the cache at `path` was last stored, if `device`'s driver wrote
    /// it: its header names the vendor, the device and the driver's cache
    /// identity, and the driver loads nothing from one that names others.
    #if os(Windows)
    private static func modified(
        _ path: String, writtenBy device: VulkanDeviceIdentity
    ) -> UInt64? {
        let file = unsafe wide(path) {
            unsafe CreateFileW(
                $0, GENERIC_READ, DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let file = unsafe file, unsafe file != INVALID_HANDLE_VALUE else { return nil }
        defer { _ = unsafe CloseHandle(file) }
        var header = [UInt8](repeating: 0, count: 32)
        var count: DWORD = 0
        let read = header.withUnsafeMutableBytes {
            unsafe ReadFile(file, $0.baseAddress, DWORD($0.count), &count, nil)
        }
        guard read, count == header.count, written(header, by: device) else { return nil }
        var stored = FILETIME()
        guard unsafe GetFileTime(file, nil, nil, &stored) else { return nil }
        return UInt64(stored.dwHighDateTime) << 32 | UInt64(stored.dwLowDateTime)
    }

    /// Create `path` and its parents. Creating a drive or a directory that
    /// exists fails, so only the result decides.
    private static func makeDirectories(_ path: String) -> Bool {
        var prefix = ""
        for component in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            prefix += prefix.isEmpty ? String(component) : "/" + component
            _ = unsafe wide(prefix) { unsafe CreateDirectoryW($0, nil) }
        }
        let attributes = unsafe wide(path) { unsafe GetFileAttributesW($0) }
        return attributes != INVALID_FILE_ATTRIBUTES
            && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
    }

    private static func environment(_ name: String) -> String? {
        unsafe wide(name) { name in
            let capacity = unsafe GetEnvironmentVariableW(name, nil, 0)
            guard capacity > 1 else { return nil }
            var value = [UInt16](repeating: 0, count: Int(capacity))
            let count = unsafe GetEnvironmentVariableW(name, &value, capacity)
            guard count > 0, count < capacity else { return nil }
            return String(decoding: value[..<Int(count)], as: UTF16.self)
        }
    }

    /// Call `body` with `string` as a NUL-terminated UTF-16 path.
    private static func wide<Result>(
        _ string: String, _ body: (UnsafePointer<UInt16>) -> Result
    ) -> Result {
        string.withCString(encodedAs: UTF16.self, body)
    }
    #else
    private static func modified(
        _ path: String, writtenBy device: VulkanDeviceIdentity
    ) -> timespec? {
        let descriptor = unsafe open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var header = [UInt8](repeating: 0, count: 32)
        let count = header.withUnsafeMutableBytes {
            unsafe read(descriptor, $0.baseAddress, $0.count)
        }
        guard count == header.count else { return nil }
        guard written(header, by: device) else { return nil }
        var status = stat()
        guard unsafe fstat(descriptor, &status) == 0 else { return nil }
        return status.st_mtim
    }

    private static func makeDirectories(_ path: String) -> Bool {
        var prefix = ""
        for component in path.split(separator: "/") {
            prefix += "/" + component
            if unsafe mkdir(prefix, 0o700) != 0, errno != EEXIST { return false }
        }
        return true
    }

    private static func environment(_ name: String) -> String? {
        guard let value = unsafe getenv(name) else { return nil }
        let string = unsafe String(cString: value)
        return string.isEmpty ? nil : string
    }
    #endif

    /// Whether `header`, a cache file's first 32 bytes, says `device`'s
    /// driver wrote it: VkPipelineCacheHeaderVersionOne holds its size, its
    /// version, the vendor, the device, then the driver's sixteen bytes.
    private static func written(_ header: [UInt8], by device: VulkanDeviceIdentity) -> Bool {
        func word(_ offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(header[offset + $1]) << UInt32(8 * $1) }
        }
        return word(0) == 32 && word(4) == 1 && word(8) == device.vendorID
            && word(12) == device.deviceID && Array(header[16...]) == device.pipelineCacheUUID
    }

    private static func hex(_ value: UInt32) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }
}
#endif
