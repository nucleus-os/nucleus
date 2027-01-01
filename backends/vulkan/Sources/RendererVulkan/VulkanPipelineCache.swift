#if os(Linux) || os(Android) || os(Windows)
import BitmeadowDiagnostics
import Renderer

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

    /// The user's pipeline cache directory, or nil when the environment
    /// names none.
    package static func user() -> VulkanPipelineCache? {
        PipelineCacheDirectory.user().map(VulkanPipelineCache.init(directory:))
    }

    /// The cache file for this program on `device`, after creating the
    /// directory; nil when the directory cannot be created. The driver
    /// discards a cache another driver version wrote, so the name carries
    /// only what selects the GPU.
    func path(for device: VulkanDeviceIdentity) -> String? {
        guard PipelineCacheDirectory.make(directory) else {
            BitmeadowLogger(subsystem: "vulkan-device").warning(
                "no pipeline cache: cannot create \(directory)")
            return nil
        }
        return directory + "/" + PipelineCacheDirectory.program + Self.suffix(for: device)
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

    // MARK: - A composer's

    /// Every composer makes the same pipelines, so all programs share one file.
    private func composerPath(for device: VulkanDeviceIdentity) -> String {
        directory + "/composition-" + Self.hex(device.vendorID) + "-"
            + Self.hex(device.deviceID) + ".vkcomposition"
    }

    /// The pipelines that a composer on `device` stored in an earlier run; none
    /// where there are none that its driver wrote.
    package func composerPipelines(for device: VulkanDeviceIdentity) -> [UInt8] {
        // A file past this is not one a composer wrote.
        guard let data = Self.contents(of: composerPath(for: device), sized: 32...(64 << 20)),
            Self.written(Array(data.prefix(32)), by: device)
        else { return [] }
        return data
    }

    /// Keep `pipelines`, which a composer on `device` made, for later runs. A run
    /// that reads meanwhile finds the old file or the new one, whole.
    package func storeComposerPipelines(_ pipelines: [UInt8], for device: VulkanDeviceIdentity) {
        guard PipelineCacheDirectory.make(directory) else { return }
        Self.replace(composerPath(for: device), with: pipelines)
    }

    #if os(Windows)
    /// All of the file at `path`, or nil where its size is outside `sizes`.
    private static func contents(of path: String, sized sizes: ClosedRange<Int>) -> [UInt8]? {
        let file = unsafe wide(path) {
            unsafe CreateFileW(
                $0, GENERIC_READ, DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let file = unsafe file, unsafe file != INVALID_HANDLE_VALUE else { return nil }
        defer { _ = unsafe CloseHandle(file) }
        var length = LARGE_INTEGER()
        guard unsafe GetFileSizeEx(file, &length) else { return nil }
        let size = unsafe Int(length.QuadPart)
        guard sizes.contains(size) else { return nil }
        let data = unsafe [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
            while count < size {
                var taken: DWORD = 0
                guard
                    unsafe ReadFile(
                        file, buffer.baseAddress! + count, DWORD(size - count), &taken, nil),
                    taken > 0
                else { break }
                count += Int(taken)
            }
        }
        return data.count == size ? data : nil
    }

    /// Put `bytes` in the file at `path` at once, or leave it as it is. Of two
    /// threads that do so together one gives up, having the same to write.
    private static func replace(_ path: String, with bytes: [UInt8]) {
        let temporary = path + ".\(GetCurrentProcessId()).tmp"
        let file = unsafe wide(temporary) {
            unsafe CreateFileW(
                $0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_ALWAYS),
                DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let file = unsafe file, unsafe file != INVALID_HANDLE_VALUE else { return }
        var written = 0
        bytes.withUnsafeBytes { bytes in
            while written < bytes.count {
                var taken: DWORD = 0
                guard
                    unsafe WriteFile(
                        file, bytes.baseAddress! + written, DWORD(bytes.count - written), &taken,
                        nil), taken > 0
                else { break }
                written += Int(taken)
            }
        }
        let isWhole = unsafe written == bytes.count && FlushFileBuffers(file)
        _ = unsafe CloseHandle(file)
        unsafe wide(temporary) { temporary in
            let isStored = unsafe wide(path) { path in
                unsafe isWhole
                    && MoveFileExW(
                        temporary, path,
                        DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
            }
            if !isStored { _ = unsafe DeleteFileW(temporary) }
        }
    }
    #else
    /// All of the file at `path`, or nil where its size is outside `sizes`.
    private static func contents(of path: String, sized sizes: ClosedRange<Int>) -> [UInt8]? {
        let descriptor = unsafe open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var status = stat()
        guard unsafe fstat(descriptor, &status) == 0, sizes.contains(Int(status.st_size))
        else { return nil }
        let size = Int(status.st_size)
        let data = unsafe [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
            while count < size {
                let taken = unsafe read(descriptor, buffer.baseAddress! + count, size - count)
                guard taken > 0 else { break }
                count += taken
            }
        }
        return data.count == size ? data : nil
    }

    /// Put `bytes` in the file at `path` at once, or leave it as it is.
    private static func replace(_ path: String, with bytes: [UInt8]) {
        var temporary = Array((path + ".XXXXXX").utf8CString)
        let descriptor = temporary.withUnsafeMutableBufferPointer {
            unsafe mkostemp($0.baseAddress!, O_CLOEXEC)
        }
        guard descriptor >= 0 else { return }
        var written = 0
        bytes.withUnsafeBytes { bytes in
            while written < bytes.count {
                let taken = unsafe write(
                    descriptor, bytes.baseAddress! + written, bytes.count - written)
                guard taken > 0 else { break }
                written += taken
            }
        }
        let isWhole = written == bytes.count && fsync(descriptor) == 0
        close(descriptor)
        temporary.withUnsafeBufferPointer {
            let isStored = unsafe isWhole && rename($0.baseAddress!, path) == 0
            if !isStored { _ = unsafe unlink($0.baseAddress!) }
        }
    }
    #endif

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
