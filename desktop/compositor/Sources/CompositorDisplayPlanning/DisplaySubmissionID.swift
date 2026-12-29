/// One accepted display commit. The device can reuse a serial on another
/// output or after replacing a binding. Request and GPU serials are unrelated.
package struct DisplaySubmissionID: Sendable, Hashable {
    package let outputID: UInt64
    package let outputGeneration: UInt64
    package let serial: UInt64

    package init(outputID: UInt64, outputGeneration: UInt64, serial: UInt64) {
        self.outputID = outputID
        self.outputGeneration = outputGeneration
        self.serial = serial
    }
}
