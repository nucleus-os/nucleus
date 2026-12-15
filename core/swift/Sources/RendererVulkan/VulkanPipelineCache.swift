#if os(Linux) || os(Android)
import NucleusDiagnostics

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#endif

/// Where a process keeps the renderer's Vulkan pipeline caches between runs:
/// one file per program and GPU, which a later run's Graphite context loads
/// so it skips the compiles this run made. A program with no cache its
/// GPU's driver wrote starts from another program's, since every program's
/// warm-up compiles the same catalog.
package struct VulkanPipelineCache: Sendable, Equatable {
    /// The directory holding the cache files; created on first use.
    package var directory: String

    package init(directory: String) {
        self.directory = directory
    }

    /// The user's cache directory: `$XDG_CACHE_HOME/nucleus/pipelines`, or
    /// `~/.cache/nucleus/pipelines` without it. Nil when neither variable
    /// names an absolute path.
    package static func user() -> VulkanPipelineCache? {
        if let cache = environment("XDG_CACHE_HOME"), cache.hasPrefix("/") {
            return VulkanPipelineCache(directory: cache + "/nucleus/pipelines")
        }
        if let home = environment("HOME"), home.hasPrefix("/") {
            return VulkanPipelineCache(directory: home + "/.cache/nucleus/pipelines")
        }
        return nil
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
            CommandLine.arguments.first.flatMap { $0.split(separator: "/").last }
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
    }

    /// What ends the name of every program's cache for `device`.
    private static func suffix(for device: VulkanDeviceIdentity) -> String {
        "-" + hex(device.vendorID) + "-" + hex(device.deviceID) + ".vkpipelines"
    }

    /// When the cache at `path` was last stored, if `device`'s driver wrote
    /// it: its header names the vendor, the device and the driver's cache
    /// identity, and the driver loads nothing from one that names others.
    private static func modified(
        _ path: String, writtenBy device: VulkanDeviceIdentity
    ) -> timespec? {
        let descriptor = unsafe open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        // VkPipelineCacheHeaderVersionOne: its size, its version, the vendor,
        // the device, then the driver's sixteen bytes.
        var header = [UInt8](repeating: 0, count: 32)
        let count = header.withUnsafeMutableBytes {
            unsafe read(descriptor, $0.baseAddress, $0.count)
        }
        guard count == header.count else { return nil }
        func word(_ offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(header[offset + $1]) << UInt32(8 * $1) }
        }
        guard word(0) == 32, word(4) == 1, word(8) == device.vendorID,
            word(12) == device.deviceID, Array(header[16...]) == device.pipelineCacheUUID
        else { return nil }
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

    private static func hex(_ value: UInt32) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }
}
#endif
