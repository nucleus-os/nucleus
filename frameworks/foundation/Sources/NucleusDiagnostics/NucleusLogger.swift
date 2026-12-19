internal import NucleusSynchronization

// Exercise: a contributor's change to one framework source.

public enum NucleusLogLevel: String, Sendable {
    case debug
    case info
    case warning
    case error
}

/// Process-wide diagnostic delivery.
public enum NucleusLogging {
    /// Identifies one installation. The destination stays installed until
    /// replaced or explicitly cancelled, even if this token is released.
    public final class Registration: Sendable {
        fileprivate init() {}

        /// Stop future selections of this sink. In-flight calls retain their
        /// receiver and may finish. Cancelling an older registration is inert.
        public func cancel() {
            NucleusLogging.remove(self)
        }
    }

    private struct Sink: Sendable {
        let registration: Registration
        let maximumRecordBytes: Int
        let receive: @Sendable (String) -> Void
    }

    private static let current = Lock<Sink?>(nil)

    /// Replace the current receiver. Calls are synchronous, may overlap or
    /// reenter, and include the prefix and newline within the UTF-8 limit.
    /// A truncated line ends at a scalar boundary. Without a receiver,
    /// native platforms use their fallback and standalone Wasm drops output.
    public static func install(
        maximumRecordBytes: Int, receive: @escaping @Sendable (String) -> Void
    ) -> Registration {
        precondition(maximumRecordBytes > 0)
        let registration = Registration()
        let next = Sink(
            registration: registration, maximumRecordBytes: maximumRecordBytes, receive: receive)
        let previous = current.withLock { sink in
            defer { sink = next }
            return sink
        }
        // Releasing a captured object can itself log.
        withExtendedLifetime(previous) {}
        return registration
    }

    private static func remove(_ registration: Registration) {
        let previous = current.withLock { sink -> Sink? in
            guard sink?.registration === registration else { return nil }
            defer { sink = nil }
            return sink
        }
        withExtendedLifetime(previous) {}
    }

    fileprivate static func emit(level: NucleusLogLevel, subsystem: String, message: String) {
        guard let sink = current.withLock({ $0 }) else {
            #if canImport(Glibc) || canImport(Android) || canImport(Darwin)
            writeFallback(level: level, subsystem: subsystem, message: message)
            #endif
            return
        }
        var line = ""
        var remaining = sink.maximumRecordBytes - 1
        fields: for field in ["[nucleus][", level.rawValue, "][", subsystem, "] ", message] {
            for scalar in field.unicodeScalars {
                guard scalar.utf8.count <= remaining else { break fields }
                remaining -= scalar.utf8.count
                line.unicodeScalars.append(scalar)
            }
        }
        line.append("\n")
        sink.receive(line)
    }
}

public struct NucleusLogger: Sendable {
    public let subsystem: String

    public init(subsystem: String) {
        precondition(!subsystem.isEmpty, "log subsystem must not be empty")
        self.subsystem = subsystem
    }

    public func debug(_ message: String) {
        NucleusLogging.emit(level: .debug, subsystem: subsystem, message: message)
    }

    public func info(_ message: String) {
        NucleusLogging.emit(level: .info, subsystem: subsystem, message: message)
    }

    public func warning(_ message: String) {
        NucleusLogging.emit(level: .warning, subsystem: subsystem, message: message)
    }

    public func error(_ message: String) {
        NucleusLogging.emit(level: .error, subsystem: subsystem, message: message)
    }
}
