/// The submission serial after which a retired client resource is free. Every
/// GPU backend retires its client imports by the same rule.
package struct ClientResourceRetirement: Sendable, Equatable {
    package let submissionSerial: UInt64

    package init(submissionSerial: UInt64) {
        self.submissionSerial = submissionSerial
    }

    package static func atMutation(
        lastSubmittedSerial: UInt64
    ) -> ClientResourceRetirement {
        ClientResourceRetirement(submissionSerial: lastSubmittedSerial)
    }

    package func isComplete(completedSubmissionSerial: UInt64) -> Bool {
        submissionSerial <= completedSubmissionSerial
    }
}
