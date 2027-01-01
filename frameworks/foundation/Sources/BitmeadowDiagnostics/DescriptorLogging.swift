#if canImport(Glibc) || canImport(Android) || canImport(Darwin) || os(Windows)
internal import BitmeadowSynchronization

#if os(Windows)
import ucrt
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif

extension BitmeadowLogging {
    // Serializing writes and replacement together lets the old owner
    // close its borrowed descriptor as soon as replacement returns.
    private static let destination = Lock<Int32>(2)

    /// Direct native fallback output to a borrowed descriptor. Keep it
    /// open until another redirect or reset completes. An installed sink
    /// takes precedence over the fallback.
    public static func redirect(toFileDescriptor descriptor: Int32) {
        precondition(descriptor >= 0, "log destination must be a valid file descriptor")
        destination.withLock { $0 = descriptor }
    }

    /// Restore standard error as the native fallback.
    public static func resetToStandardError() {
        destination.withLock { $0 = 2 }
    }

    static func writeFallback(
        level: BitmeadowLogLevel,
        subsystem: String,
        message: String
    ) {
        let line = "[bitmeadow][\(level.rawValue)][\(subsystem)] \(message)\n"
        let bytes = Array(line.utf8)
        destination.withLock { descriptor in
            bytes.withUnsafeBytes { buffer in
                guard var cursor = buffer.baseAddress else { return }
                var remaining = buffer.count
                while remaining > 0 {
                    #if os(Windows)
                    // The C runtime's descriptors, where 2 is standard error.
                    let written = Int(
                        unsafe _write(descriptor, cursor, UInt32(clamping: remaining)))
                    #else
                    let written = unsafe write(descriptor, cursor, remaining)
                    #endif
                    guard written > 0 else {
                        #if !os(Windows)
                        // Windows writes are not interrupted by signals.
                        if written < 0 && errno == EINTR { continue }
                        #endif
                        return
                    }
                    unsafe cursor = unsafe cursor.advanced(by: written)
                    remaining -= written
                }
            }
        }
    }
}
#endif
