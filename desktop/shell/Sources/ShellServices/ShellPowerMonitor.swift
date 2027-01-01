import LinuxReactor
import BitmeadowDiagnostics

/// A single bus connection and the subscriptions that die with it.
@MainActor
protocol PowerConnection: AnyObject {
    var fileDescriptor: Int32 { get }
    var pollEvents: Int16 { get }
    var onChange: ((BatteryReading) -> Void)? { get set }
    func start() throws
    func timeoutMicroseconds() -> UInt64?
    func dispatch() throws -> Bool
}

/// Keep the retry deadline in the shell reactor. A missing service on a
/// live bus uses owner notifications instead of polling for a battery.
@MainActor
package final class ShellPowerMonitor: LinuxReactorSource {
    private let now: () -> UInt64
    private let connect: () throws -> any PowerConnection
    private var source: (any PowerConnection)?
    private var retryAt: UInt64?
    private var delaySeconds: UInt64 = 1
    private var reading: BatteryReading?
    package var onChange: ((BatteryReading) -> Void)?

    package convenience init(nowNanoseconds: @escaping () -> UInt64) {
        self.init(nowNanoseconds: nowNanoseconds, connect: UPowerService.open)
    }

    init(
        nowNanoseconds: @escaping () -> UInt64, connect: @escaping () throws -> any PowerConnection
    ) {
        now = nowNanoseconds
        self.connect = connect
        retryAt = 0
    }

    package var fileDescriptor: Int32 { source?.fileDescriptor ?? -1 }
    package var pollEvents: Int16 { source?.pollEvents ?? 0 }

    package func timeoutMicroseconds() -> UInt64? {
        guard let retryAt else { return source?.timeoutMicroseconds() }
        let current = now()
        return retryAt > current ? (retryAt - current + 999) / 1_000 : 0
    }

    @discardableResult
    package func process() -> Bool {
        do {
            if let source { return try source.dispatch() }
            guard timeoutMicroseconds() == 0 else { return false }
            let next = try connect()
            source = next
            next.onChange = { [weak self, weak next] value in
                guard let self, let next, next === self.source else { return }
                // A reading shows that the bus answers. Connecting does not.
                delaySeconds = 1
                self.publish(value)
            }
            try next.start()
            retryAt = nil
            return true
        } catch {
            transportDidFail(operation: String(describing: error))
            return false
        }
    }

    package func transportDidFail(operation: String) {
        BitmeadowLogger(subsystem: "shell-power").warning(
            "\(operation), retrying in \(delaySeconds)s")
        source?.onChange = nil
        source = nil
        retryAt = now() + delaySeconds * 1_000_000_000
        delaySeconds = min(60, delaySeconds * 2)
        publish(BatteryReading(isPresent: false))
    }

    private func publish(_ next: BatteryReading) {
        guard next != reading else { return }
        reading = next
        onChange?(next)
    }
}
