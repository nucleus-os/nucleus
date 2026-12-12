enum XdgConfigureLedgerError: Error, Equatable {
    case invalidSerial
}

/// Ordered configure/ack/commit state for one xdg_surface.
///
/// An `ack_configure` is double-buffered: the commit after it carries the
/// acknowledgement in its content update, and the acknowledgement applies
/// when that update does. A buffered update consumes the configure applied
/// with it or before it.
@MainActor
final class XdgConfigureLedger {
    private(set) var outstanding: [XdgConfigureRecord] = []
    /// Acknowledged since the last commit; the next commit takes it.
    private var pendingAcknowledgement: XdgConfigureRecord?
    /// The latest acknowledgement any commit took, applied or still queued.
    private var latestAcknowledgement: XdgConfigureRecord?
    /// Applied with an update, and not yet consumed by a buffer.
    private(set) var applied: XdgConfigureRecord?
    private(set) var lastConsumed: XdgConfigureRecord?

    func append(_ record: XdgConfigureRecord) {
        outstanding.append(record)
    }

    func contains(serial: XdgConfigureSerial) -> Bool {
        outstanding.contains { $0.serial == serial }
            || pendingAcknowledgement?.serial == serial
            || latestAcknowledgement?.serial == serial
            || applied?.serial == serial
            || lastConsumed?.serial == serial
    }

    func acknowledge(
        serial: XdgConfigureSerial
    ) throws(XdgConfigureLedgerError) {
        guard
            let index = outstanding.firstIndex(where: {
                $0.serial == serial
            })
        else {
            throw .invalidSerial
        }
        pendingAcknowledgement = outstanding[index]
        outstanding.removeFirst(index + 1)
    }

    /// The acknowledgement a commit's content update carries.
    func takePendingAcknowledgement() -> XdgConfigureRecord? {
        defer { pendingAcknowledgement = nil }
        if let pendingAcknowledgement { latestAcknowledgement = pendingAcknowledgement }
        return pendingAcknowledgement
    }

    /// An update carrying `record` applied.
    func apply(_ record: XdgConfigureRecord?) {
        if let record { applied = record }
    }

    /// A buffered update applied: it consumes the applied acknowledgement.
    @discardableResult
    func consumeApplied() -> XdgConfigureRecord? {
        guard let applied else { return nil }
        self.applied = nil
        lastConsumed = applied
        return applied
    }

    func resetForUnmap() {
        outstanding = []
        pendingAcknowledgement = nil
        applied = nil
        lastConsumed = nil
        latestAcknowledgement = nil
    }
}
