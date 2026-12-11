#if os(Linux) || os(Android)
import NucleusDiagnostics

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#endif

/// Where a process keeps the renderer's Vulkan pipeline caches between runs:
/// one file per program and GPU, which a later run's Graphite context loads
/// so it skips the compiles this run made.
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
        return directory + "/" + name + "-" + Self.hex(device.vendorID) + "-"
            + Self.hex(device.deviceID) + ".vkpipelines"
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
