/// Writable buffers for one output binding. Every reader and writer keeps
/// the same reservation through its own completion. A cancelled recording
/// returns its buffer simply by dropping the only reservation.
package final class OutputBufferPool<Buffer> {
    package final class Reservation {
        package let buffer: Buffer

        fileprivate init(_ buffer: Buffer) {
            self.buffer = buffer
        }
    }

    private struct Slot {
        let buffer: Buffer
        weak var reservation: Reservation?
    }

    private var slots: [Slot]

    package init(_ buffers: [Buffer]) {
        slots = buffers.map { Slot(buffer: $0) }
    }

    package var count: Int { slots.count }

    /// The pool observes reservations weakly. A reservation keeps its
    /// allocation alive even after the whole binding has been retired.
    package func reserve() -> Reservation? {
        guard let index = slots.firstIndex(where: { $0.reservation == nil }) else { return nil }
        let reservation = Reservation(slots[index].buffer)
        slots[index].reservation = reservation
        return reservation
    }
}
