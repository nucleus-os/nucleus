import Testing

@testable import NucleusShellServices

@MainActor
private final class BatterySource: PowerConnection {
    let fileDescriptor: Int32
    var pollEvents: Int16 { 1 }
    var onChange: ((BatteryReading) -> Void)?

    init(_ fd: Int32) { fileDescriptor = fd }

    func start() {
        onChange?(BatteryReading(isPresent: true, percentage: 80))
    }

    func timeoutMicroseconds() -> UInt64? { nil }
    func dispatch() throws -> Bool { throw Unavailable() }
}

private struct Unavailable: Error {}

@MainActor
@Test func powerReconnectsWithoutAcceptingEventsFromAnOldConnection() throws {
    var clock: UInt64 = 0
    let first = BatterySource(42)
    let replacement = BatterySource(43)
    var attempts = 0
    let monitor = ShellPowerMonitor(nowNanoseconds: { clock }) {
        attempts += 1
        switch attempts {
        case 1: return first
        case 2: throw Unavailable()
        default: return replacement
        }
    }
    var readings: [BatteryReading] = []
    monitor.onChange = { readings.append($0) }
    #expect(monitor.process())
    let delayed = try #require(first.onChange)
    #expect(!monitor.process())
    #expect(monitor.fileDescriptor == -1)
    #expect(readings.map(\.isPresent) == [true, false])
    #expect(!monitor.process())
    #expect(attempts == 1)
    clock += try #require(monitor.timeoutMicroseconds()) * 1_000
    #expect(!monitor.process())
    #expect(attempts == 2)
    clock += try #require(monitor.timeoutMicroseconds()) * 1_000
    #expect(monitor.process())
    #expect(monitor.fileDescriptor == 43)
    #expect(monitor.timeoutMicroseconds() == nil)
    delayed(BatteryReading(isPresent: false))
    #expect(readings.map(\.isPresent) == [true, false, true])
    monitor.transportDidFail(operation: "hangup")
    #expect(monitor.fileDescriptor == -1)
    #expect(readings.last?.isPresent == false)
}
