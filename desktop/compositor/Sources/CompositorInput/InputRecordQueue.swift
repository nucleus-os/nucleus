/// How much input the seat holds and serves at once.
package struct InputServiceLimits: Equatable, Sendable {
    /// The most records the queue between source and seat holds.
    package var queueCapacity: Int
    /// Slots only a transition may take, so motion that fills the queue
    /// cannot hold a press, a release or a device change back behind it.
    package var transitionReserve: Int
    /// The most records the seat interprets in one turn of the compositor's
    /// loop. Input left over takes the next turn, without waiting for the
    /// device to become readable again.
    package var recordsPerTurn: Int

    package init(queueCapacity: Int, transitionReserve: Int, recordsPerTurn: Int) {
        precondition(queueCapacity > 0 && recordsPerTurn > 0)
        precondition((0..<queueCapacity).contains(transitionReserve))
        self.queueCapacity = queueCapacity
        self.transitionReserve = transitionReserve
        self.recordsPerTurn = recordsPerTurn
    }

    /// A 1 kHz mouse reports eight records in a 120 Hz refresh and an 8 kHz
    /// one 67, so a turn serves a refresh's input from the fastest device.
    package static let standard = InputServiceLimits(
        queueCapacity: 256, transitionReserve: 32, recordsPerTurn: 64)
}

/// The records a source acquired and the seat has yet to interpret, in
/// order. A source stops reading when a record does not fit, so the queue
/// never drops one: its device's own queue holds the rest.
package struct InputRecordQueue {
    package let limits: InputServiceLimits
    private var records: [AcquiredInput?]
    private var head = 0
    package private(set) var count = 0

    package init(limits: InputServiceLimits) {
        self.limits = limits
        records = Array(repeating: nil, count: limits.queueCapacity)
    }

    package var isEmpty: Bool { count == 0 }

    /// Whether an event of this kind fits: a transition may take the
    /// reserve, other events only the rest.
    package func admits(transition: Bool) -> Bool {
        count < limits.queueCapacity - (transition ? 0 : limits.transitionReserve)
    }

    /// Append a record the source found `admits`.
    package mutating func append(_ record: AcquiredInput) {
        precondition(count < limits.queueCapacity, "input queue is full")
        records[(head + count) % limits.queueCapacity] = record
        count += 1
    }

    package mutating func removeFirst() -> AcquiredInput? {
        guard count > 0, let record = records[head] else { return nil }
        records[head] = nil
        head = (head + 1) % limits.queueCapacity
        count -= 1
        return record
    }
}
