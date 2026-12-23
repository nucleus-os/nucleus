/// Which revision each output has on its way, and which it has committed.
struct OutputRevisions {
    private var submitted: [UInt64: UInt64] = [:]
    private var shown: [UInt64: UInt64] = [:]

    mutating func submit(_ revision: UInt64, to output: UInt64) { submitted[output] = revision }

    /// Take the output's frame back from its way, and return its revision.
    mutating func finish(_ output: UInt64, committed: Bool) -> UInt64? {
        guard let revision = submitted.removeValue(forKey: output) else { return nil }
        if committed { shown[output] = revision }
        return revision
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
