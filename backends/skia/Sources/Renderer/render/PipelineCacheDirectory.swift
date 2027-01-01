#if os(Linux) || os(Android) || os(Windows)
#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif os(Windows)
import WinSDK
#endif

/// Where the renderer's devices keep compiled pipelines between runs.
package enum PipelineCacheDirectory {
    /// The user's cache directory: `$XDG_CACHE_HOME/bitmeadow/pipelines`, or
    /// `~/.cache/bitmeadow/pipelines` without it, and
    /// `%LOCALAPPDATA%/bitmeadow/pipelines` on Windows. Nil when no variable
    /// names the directory.
    package static func user() -> String? {
        #if os(Windows)
        return environment("LOCALAPPDATA").map { $0 + "/bitmeadow/pipelines" }
        #else
        if let cache = environment("XDG_CACHE_HOME"), cache.hasPrefix("/") {
            return cache + "/bitmeadow/pipelines"
        }
        if let home = environment("HOME"), home.hasPrefix("/") {
            return home + "/.cache/bitmeadow/pipelines"
        }
        return nil
        #endif
    }

    /// This program's name, which its cache files' names start with.
    package static var program: String {
        let program =
            CommandLine.arguments.first
            .flatMap { $0.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last }
            .map(String.init) ?? ""
        return program.isEmpty ? "renderer" : program
    }

    #if os(Windows)
    /// Create `path` and its parents. Creating a drive or a directory that
    /// exists fails, so only the result decides.
    package static func make(_ path: String) -> Bool {
        var prefix = ""
        for component in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            prefix += prefix.isEmpty ? String(component) : "/" + component
            _ = prefix.withCString(encodedAs: UTF16.self) {
                unsafe CreateDirectoryW($0, nil)
            }
        }
        let attributes = path.withCString(encodedAs: UTF16.self) {
            unsafe GetFileAttributesW($0)
        }
        return attributes != INVALID_FILE_ATTRIBUTES
            && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
    }

    private static func environment(_ name: String) -> String? {
        name.withCString(encodedAs: UTF16.self) { name in
            let capacity = unsafe GetEnvironmentVariableW(name, nil, 0)
            guard capacity > 1 else { return nil }
            var value = [UInt16](repeating: 0, count: Int(capacity))
            let count = unsafe GetEnvironmentVariableW(name, &value, capacity)
            guard count > 0, count < capacity else { return nil }
            return String(decoding: value[..<Int(count)], as: UTF16.self)
        }
    }
    #else
    /// Create `path` and its parents.
    package static func make(_ path: String) -> Bool {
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
}
#endif
