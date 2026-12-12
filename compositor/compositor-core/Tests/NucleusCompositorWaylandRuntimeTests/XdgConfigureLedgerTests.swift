import Testing

@testable import NucleusCompositorWaylandRuntime

@MainActor
@Suite struct XdgConfigureLedgerTests {
    private static func record(_ serial: UInt32) -> XdgConfigureRecord {
        XdgConfigureRecord(
            serial: configureSerial(serial),
            roleState: .toplevel(
                XdgToplevelConfigure(
                    width: Int32(serial), height: 600, states: [])),
            initial: serial == 1)
    }

    private static func configureSerial(
        _ rawValue: UInt32
    ) -> XdgConfigureSerial {
        XdgConfigureSerial(rawValue: rawValue)
    }

    @Test func acknowledgingNewestConsumesOlderOutstandingRecords() throws {
        let ledger = XdgConfigureLedger()
        ledger.append(Self.record(1))
        ledger.append(Self.record(2))
        ledger.append(Self.record(3))

        try ledger.acknowledge(serial: Self.configureSerial(2))
        #expect(ledger.outstanding.map(\.serial.rawValue) == [3])
        let committed = ledger.takePendingAcknowledgement()
        #expect(committed?.serial.rawValue == 2)
        ledger.apply(committed)
        #expect(ledger.consumeApplied()?.serial.rawValue == 2)
        #expect(ledger.lastConsumed?.serial.rawValue == 2)
    }

    @Test func duplicateUnknownAndStaleAcknowledgementsFail() throws {
        let ledger = XdgConfigureLedger()
        ledger.append(Self.record(10))
        try ledger.acknowledge(serial: Self.configureSerial(10))

        #expect(throws: XdgConfigureLedgerError.invalidSerial) {
            try ledger.acknowledge(serial: Self.configureSerial(10))
        }
        #expect(throws: XdgConfigureLedgerError.invalidSerial) {
            try ledger.acknowledge(serial: Self.configureSerial(9))
        }
        ledger.apply(ledger.takePendingAcknowledgement())
        ledger.consumeApplied()
        #expect(throws: XdgConfigureLedgerError.invalidSerial) {
            try ledger.acknowledge(serial: Self.configureSerial(10))
        }
    }

    @Test func laterUnackedConfigureDoesNotReplaceCommittedAck() throws {
        let ledger = XdgConfigureLedger()
        ledger.append(Self.record(20))
        try ledger.acknowledge(serial: Self.configureSerial(20))
        ledger.append(Self.record(21))

        ledger.apply(ledger.takePendingAcknowledgement())
        #expect(ledger.consumeApplied()?.serial.rawValue == 20)
        #expect(ledger.outstanding.map(\.serial.rawValue) == [21])
    }

    /// An acknowledgement belongs to the commit after it: a commit waiting in
    /// the surface's queue carries its own, and a later acknowledgement waits
    /// for the later commit.
    @Test func anAcknowledgementAppliesWithTheCommitThatTookIt() throws {
        let ledger = XdgConfigureLedger()
        ledger.append(Self.record(40))
        ledger.append(Self.record(41))
        try ledger.acknowledge(serial: Self.configureSerial(40))
        let queued = ledger.takePendingAcknowledgement()
        try ledger.acknowledge(serial: Self.configureSerial(41))
        #expect(ledger.applied == nil)

        ledger.apply(queued)
        #expect(ledger.consumeApplied()?.serial.rawValue == 40)
        let later = ledger.takePendingAcknowledgement()
        #expect(later?.serial.rawValue == 41)
        #expect(ledger.contains(serial: Self.configureSerial(41)))
        ledger.apply(later)
        #expect(ledger.consumeApplied()?.serial.rawValue == 41)
    }

    @Test func unmapResetsEveryConfigureEpoch() throws {
        let ledger = XdgConfigureLedger()
        ledger.append(Self.record(30))
        try ledger.acknowledge(serial: Self.configureSerial(30))
        ledger.apply(ledger.takePendingAcknowledgement())
        ledger.consumeApplied()
        ledger.append(Self.record(31))
        ledger.resetForUnmap()

        #expect(ledger.outstanding.isEmpty)
        #expect(ledger.applied == nil)
        #expect(ledger.lastConsumed == nil)
        #expect(!ledger.contains(serial: Self.configureSerial(30)))
        #expect(!ledger.contains(serial: Self.configureSerial(31)))
    }
}

extension XdgConfigureLedgerTests {
    @Test func unmapDiscardsAnAcknowledgementWaitingForCommit() throws {
        let ledger = XdgConfigureLedger()
        ledger.append(Self.record(30))
        try ledger.acknowledge(serial: Self.configureSerial(30))
        ledger.resetForUnmap()
        #expect(ledger.takePendingAcknowledgement() == nil)
    }
}
