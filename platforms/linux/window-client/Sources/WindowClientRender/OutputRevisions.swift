/// Which revision each output has on its way, and which it has committed.
struct OutputRevisions {
    struct Submission: Equatable {
        let revision: UInt64
        /// Nil outside startup. An empty set still confirms a posted surface.
        let resident: Set<UInt64>?
    }

    private var submitted: [UInt64: Submission] = [:]
    private var shown: [UInt64: UInt64] = [:]

    mutating func submit(_ revision: UInt64, to output: UInt64, resident: Set<UInt64>? = nil) {
        submitted[output] = Submission(revision: revision, resident: resident)
    }

    /// A rejected submission made neither its revision nor its images visible.
    mutating func finish(_ output: UInt64, committed: Bool) -> Submission? {
        guard let frame = submitted.removeValue(forKey: output) else { return nil }
        if committed { shown[output] = frame.revision }
        return frame
    }

    mutating func remove(_ output: UInt64) {
        submitted[output] = nil
        shown[output] = nil
    }

    /// Whether a frame on its way must land before `revision` has been shown.
    /// An output that always moves always has one, but once it has shown the
    /// revision, further frames of it hold nothing back.
    func awaits(_ revision: UInt64) -> Bool {
        submitted.keys.contains { shown[$0, default: 0] < revision }
    }
}
