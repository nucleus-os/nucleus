// LinuxMemoryPressure — the kernel's pressure stall information as a reactor
// source.

#if os(Linux)
import Glibc

/// Reports when programs on this machine wait for memory and little is left.
///
/// The kernel wakes the descriptor at most once every two seconds, and only
/// while tasks stall. That comes before anything is killed, so there is still
/// time to give memory back. A stall alone says too little: programs also wait
/// while the kernel defragments memory that is mostly free.
@MainActor
@safe package final class LinuxMemoryPressure: LinuxReactorSource {
    /// Some task waited 150 ms in two seconds, the shortest window a program
    /// without privileges may ask for.
    private static let trigger = "some 150000 2000000"

    private var descriptor: Int32
    package var onPressure: (@MainActor () -> Void)?

    /// Returns nil when the kernel has no pressure information, as one built
    /// or booted without it.
    package init?(path: String = "/proc/pressure/memory") {
        let fd = unsafe open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        // The kernel reads the terminator as the end of the trigger.
        let length = Self.trigger.utf8.count + 1
        guard unsafe write(fd, Self.trigger, length) == length else {
            close(fd)
            return nil
        }
        descriptor = fd
    }

    isolated deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    package var fileDescriptor: Int32 { descriptor }
    package var pollEvents: Int16 { Int16(POLLPRI) }
    package func timeoutMicroseconds() -> UInt64? { nil }

    /// The poll consumed the event, so nothing is left to read.
    @discardableResult
    package func process() -> Bool {
        guard Self.isShort(Self.memoryInformation()) else { return false }
        onPressure?()
        return true
    }

    /// Whether less than a tenth of the memory `information`, the text of
    /// `/proc/meminfo`, describes can still be given out.
    static func isShort(_ information: String) -> Bool {
        func kilobytes(_ name: String) -> UInt64? {
            information.split(separator: "\n").first { $0.hasPrefix(name) }
                .flatMap { UInt64($0.drop { !$0.isNumber }.prefix { $0.isNumber }) }
        }
        guard let total = kilobytes("MemTotal:"), let available = kilobytes("MemAvailable:")
        else { return false }
        return available < total / 10
    }

    private static func memoryInformation() -> String {
        let fd = unsafe open("/proc/meminfo", O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return "" }
        defer { close(fd) }
        // Both values are among the first lines.
        return withUnsafeTemporaryAllocation(byteCount: 512, alignment: 1) { buffer in
            let count = unsafe read(fd, buffer.baseAddress, buffer.count)
            return unsafe String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
        }
    }

    /// Losing the signal costs an early release of memory and nothing else.
    package func transportDidFail(operation: String) {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
    }
}
#endif
