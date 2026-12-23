// LinuxMemoryPressure — the kernel's pressure stall information as a reactor
// source.

#if os(Linux)
import Glibc

/// Reports when programs on this machine start to wait for memory.
///
/// The kernel wakes the descriptor at most once every two seconds, and only
/// while tasks stall. That comes before anything is killed, so there is still
/// time to give memory back.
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
        onPressure?()
        return true
    }

    /// Losing the signal costs an early release of memory and nothing else.
    package func transportDidFail(operation: String) {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
    }
}
#endif
